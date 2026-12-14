# Build a signed Windows agent release

Run only on a dedicated, trusted Windows x64 signing workstation, in a fresh PowerShell 7 process. Use a clean full checkout of the reviewed `osvendor/cloudcom` main commit with a successful CloudCom CI push run. Keep the current signed `binariesVersion` pinned until guarded promotion succeeds. Choose a higher three-part MSI version on the server's major and minor release line. Server-only upgrades do not require a new native build.

Install Node.js, Git, authenticated GitHub CLI with repository and Actions read access, Windows tar and expand, Go at the exact `agent/go.mod` version, go-winres, WiX with matching Util extension, and .NET. Configure the approved Microsoft signing tools directory and profile for [Invoke-ArtifactSigning.ps1](../Invoke-ArtifactSigning.ps1). Use the existing external Ed25519 artifact private key. Keep it and any authentication material outside Git, CI and build output.

Supply absolute paths and a new empty destination name outside the checkout. The destination must not yet exist.

```powershell
$build = @{
    Version        = $nextNativeVersion
    SourceCommit   = $reviewedFullCommitHash
    OutputRoot     = $newOutputPath
    GoExe          = $goPath
    WinresExe      = $goWinresPath
    WixDirectory   = $wixDirectory
    DotnetRoot     = $dotnetDirectory
    PrivateKeyPath = $externalArtifactKeyPath
}
& ./scripts/cloudcom/signing/breeze/Build-SignedBreeze.ps1 @build
```

This contacts GitHub and Microsoft and consumes signing operations. The script archives the pinned commit, builds and signs agent, backup, watchdog and user-helper, embeds them in the self-host MSI and signs that MSI. It checks signatures, timestamps, versions, publisher and embedded executable hashes, then verifies source provenance again and signs the final inventory and archive receipt. If any step fails, do not publish partial output.

Use `native-signed/fleet.zip`, `release.json` and `release.sig` from the same successful run with the existing guarded validation and promotion procedure. Packaging does not deploy or update pins. After successful promotion, run [record-promotion.mjs](../record-promotion.mjs) with the extracted `native-signed/fleet` directory and the production promotion receipt.

To verify an existing build without signing, run `Confirm-ReleaseSignatures.ps1 -Version $version -Dist $distDirectory`. This reads the MSI database and cabinet without installing it. Run `node --test scripts/cloudcom/signing/breeze/release-source.test.mjs` for offline input checks.

A signing station with a trusted local Node wrapper for GitHub CLI may set CLOUDCOM_GH_BRIDGE to its absolute path instead of using gh on PATH. Keep that wrapper outside the checkout. The bridge receives only read-only GitHub API arguments.
