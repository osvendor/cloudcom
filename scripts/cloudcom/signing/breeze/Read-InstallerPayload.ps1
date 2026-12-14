# Extract through the read-only database API, never execute installer actions.
param([string]$Msi,[string]$Version,[hashtable]$Hashes)
$ErrorActionPreference='Stop'
if (!('CloudCom.MsiStream' -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Runtime.InteropServices;
namespace CloudCom {
 public static class MsiStream {
  [DllImport("msi.dll", CharSet=CharSet.Unicode)] static extern uint MsiOpenDatabaseW(string file, IntPtr mode, out uint db);
  [DllImport("msi.dll", CharSet=CharSet.Unicode)] static extern uint MsiDatabaseOpenViewW(uint db, string sql, out uint view);
  [DllImport("msi.dll")] static extern uint MsiViewExecute(uint view, uint record);
  [DllImport("msi.dll")] static extern uint MsiViewFetch(uint view, out uint record);
  [DllImport("msi.dll")] static extern uint MsiRecordReadStream(uint record, uint field, [Out] byte[] bytes, ref uint size);
  [DllImport("msi.dll")] static extern uint MsiCloseHandle(uint handle);
  static void Check(uint code) { if (code != 0) throw new IOException("MSI read failed: " + code); }
  public static void CopyCab(string msi, string target) {
   uint db=0, view=0, row=0;
   try {
    Check(MsiOpenDatabaseW(msi, IntPtr.Zero, out db));
    Check(MsiDatabaseOpenViewW(db, "SELECT Data FROM _Streams WHERE Name='cab1.cab'", out view));
    Check(MsiViewExecute(view, 0));
    Check(MsiViewFetch(view, out row));
    using (var file = new FileStream(target, FileMode.CreateNew, FileAccess.Write)) {
     var data = new byte[65536];
     while (true) {
      uint size = (uint)data.Length;
      Check(MsiRecordReadStream(row, 1, data, ref size));
      if (size == 0) break;
      file.Write(data, 0, (int)size);
     }
    }
   } finally {
    if (row != 0) MsiCloseHandle(row);
    if (view != 0) MsiCloseHandle(view);
    if (db != 0) MsiCloseHandle(db);
   }
  }
 }
}
"@
}
$installer=New-Object -ComObject WindowsInstaller.Installer
$db=$installer.OpenDatabase($Msi,0)
foreach ($property in @{ProductVersion=$Version;ProductName='Breeze Agent (Self-Hosted)'}.GetEnumerator()) {
    $view=$db.OpenView("SELECT Value FROM Property WHERE Property='$($property.Key)'")
    $view.Execute()
    if ($view.Fetch().StringData(1) -cne $property.Value) { throw "Unexpected MSI $($property.Key)" }
    $view.Close()
}
$view=$db.OpenView('SELECT Cabinet FROM Media')
$view.Execute()
if ($view.Fetch().StringData(1) -cne '#cab1.cab' -or $view.Fetch()) { throw 'Expected one embedded MSI cabinet' }
$view.Close()
$view=$db.OpenView('SELECT File,FileName FROM File')
$view.Execute()
$ids=@{}
while ($row=$view.Fetch()) {
    $name=($row.StringData(2) -split '\|')[-1]
    if ($name -notmatch '\.(exe|dll|sys|msi)$') { continue }
    $asset=$name -replace '\.exe$','-windows-amd64.exe'
    $id=$row.StringData(1)
    if ($id -notmatch '^filBreeze[A-Za-z]+Exe$' -or $ids.ContainsKey($asset) -or !$Hashes.ContainsKey($asset)) {throw "Unexpected MSI file: $name"}
    $ids[$asset]=$id
}
$view.Close()
if ($ids.Count -ne 4) { throw 'Expected four embedded agent executables' }
$temp=New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')))
try {
    $cab=Join-Path $temp.FullName 'payload.cab'
    [CloudCom.MsiStream]::CopyCab($Msi,$cab)
    foreach($entry in $ids.GetEnumerator()){
        & "$env:SystemRoot\System32\expand.exe" $cab "-F:$($entry.Value)" $temp.FullName | Out-Null
        if ($LASTEXITCODE -or (Get-FileHash -LiteralPath (Join-Path $temp.FullName $entry.Value)).Hash -ne $Hashes[$entry.Key]) {
            throw "MSI bytes differ from signed release asset: $($entry.Key)"
        }
    }
} finally {
    foreach ($leaf in @('payload.cab') + @($ids.Values)) {
        $item=Join-Path $temp.FullName $leaf
        if (Test-Path -LiteralPath $item -PathType Leaf) { Remove-Item -LiteralPath $item }
    }
    [IO.Directory]::Delete($temp.FullName)
}
