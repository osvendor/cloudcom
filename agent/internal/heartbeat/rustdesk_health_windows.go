//go:build windows

package heartbeat

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/breeze-rmm/agent/internal/securefs"
	"github.com/go-ole/go-ole"
	"github.com/go-ole/go-ole/oleutil"
	"github.com/pelletier/go-toml/v2"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

func (h *Heartbeat) rustDeskHealthForBeat() *RustDeskHealth {
	if !h.isService {
		return nil
	}
	return h.managedHostHealth.read(time.Now(), probeRustDeskHealth)
}

// Keep the policy version and paired hashes in sync with enforce-managed-host.ps1.
func rustDeskPayload(exe, dll string) string {
	switch exe + ":" + dll {
	case "091b1413c40d9a388121b48ad0bf36f49cf16b3efda26ed60647ebf16c5f78e4:623bcadf7881742a75130a3d8d388321b180f83708d6c936b9ae25f2ecd27876":
		return "healthy"
	case "091b1413c40d9a388121b48ad0bf36f49cf16b3efda26ed60647ebf16c5f78e4:5598ca6f1425aa6eccdf1812368be767d2ffce22c850ee755dab97e914b43f8f",
		"cc26df58cc94d6964202193e73c27d19694c9c09ab286c66943c66889969eadf:c3940276d907a924fd4285f20148cce079564a0bbcb22dc561b617d0fa3eb3e3",
		"adf4c6313fb717fb62b6447a67cf5406207228945abc2fb799e04e89210975be:b5e885348145403a7a5c10d130dcd45916129d7d9037de1fdfaf5f831e81b6e7",
		"adf4c6313fb717fb62b6447a67cf5406207228945abc2fb799e04e89210975be:c148da5134774b9572e2251db8a8fb189a91e5df118e18cc7b63f6426d88e60e":
		return "update"
	default:
		return "payload"
	}
}

func rdFileOK(p string, limit int64) bool {
	if !filepath.IsAbs(p) || securefs.EnsureNoReparsePointsAlong(filepath.Dir(p), filepath.Base(p)) != nil {
		return false
	}
	st, err := os.Lstat(p)
	return err == nil && st.Mode().IsRegular() && st.Size() > 0 && st.Size() <= limit
}

func rdDigest(path string) string {
	const limit = 256 << 20
	if !rdFileOK(path, limit) {
		return ""
	}
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	h := sha256.New()
	if n, err := io.Copy(h, io.LimitReader(f, limit+1)); err != nil || n > limit {
		return ""
	}
	return hex.EncodeToString(h.Sum(nil))
}

func rdRoute(path string) bool {
	const limit = 1 << 20
	if !rdFileOK(path, limit) {
		return false
	}
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	var cfg struct {
		Options map[string]string `toml:"options"`
	}
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || len(b) > limit || toml.Unmarshal(b, &cfg) != nil {
		return false
	}
	defer zeroBytes(b)
	sum := sha256.Sum256([]byte(cfg.Options["custom-rendezvous-server"] + "\n" + cfg.Options["relay-server"] + "\n" + cfg.Options["key"]))
	return hex.EncodeToString(sum[:]) == "8250492642f1620a69ebf74d9ae1a610ef9845b9b13c36b2ac59fd1ec67ae095"
}

func probeRustDeskHealth() string {
	data, err := windows.KnownFolderPath(windows.FOLDERID_ProgramData, windows.KF_FLAG_DEFAULT)
	if err != nil {
		return "unknown"
	}
	if _, err := os.Lstat(filepath.Join(data, `CloudCom\ManagedHostUpgrade69\manual-review.json`)); err == nil {
		return "hold"
	} else if !os.IsNotExist(err) {
		return "unknown"
	}
	pf, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFiles, windows.KF_FLAG_DEFAULT)
	if err != nil {
		return "unknown"
	}
	exe := filepath.Join(pf, "RustDesk", "RustDesk.exe")
	manager, err := mgr.Connect()
	if err != nil {
		return "unknown"
	}
	defer manager.Disconnect()
	service, err := manager.OpenService("RustDesk")
	if errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return "missing"
	}
	if err != nil {
		return "unknown"
	}
	defer service.Close()
	cfg, err := service.Config()
	if err != nil {
		return "unknown"
	}
	path, err := installedRustDeskServicePath()
	if err != nil || !strings.EqualFold(exe, path) || !strings.EqualFold(strings.Join(strings.Fields(cfg.BinaryPathName), " "), `"`+exe+`" --service`) {
		return "service"
	}
	st, err := service.Query()
	if err != nil {
		return "unknown"
	}
	if st.State != svc.Running || cfg.StartType != mgr.StartAutomatic {
		return "service"
	}
	if result := rustDeskPayload(rdDigest(exe), rdDigest(filepath.Join(filepath.Dir(exe), "librustdesk.dll"))); result != "healthy" {
		// The attempt marker persists even after success. Only gate a retry.
		if result == "update" {
			if _, err := os.Lstat(filepath.Join(data, `CloudCom\ManagedHostUpdates\1.5.5.3\started.json`)); err == nil {
				return "hold"
			} else if !os.IsNotExist(err) {
				return "unknown"
			}
		}
		return result
	}
	if !rdFileOK(filepath.Join(nativeTargetDir(), "native-admission.dpapi"), nativeTargetLimit) {
		return "enrollment"
	}
	root, err := windows.GetSystemWindowsDirectory()
	if err != nil {
		return "unknown"
	}
	if !rdRoute(filepath.Join(root, `ServiceProfiles\LocalService\AppData\Roaming\RustDesk\config\RustDesk2.toml`)) {
		return "routing"
	}
	return rdFirewall(exe)
}

// Inspect effective inbound rules through Windows Firewall's read-only COM properties.
func rdFirewall(exe string) string {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err := ole.CoInitializeEx(0, ole.COINIT_MULTITHREADED); err != nil {
		return "unknown"
	}
	defer ole.CoUninitialize()
	obj, err := oleutil.CreateObject("HNetCfg.FwPolicy2")
	if err != nil {
		return "unknown"
	}
	defer obj.Release()
	policy, err := obj.QueryInterface(ole.IID_IDispatch)
	if err != nil {
		return "unknown"
	}
	defer policy.Release()
	rules, err := oleutil.GetProperty(policy, "Rules")
	if err != nil {
		return "unknown"
	}
	defer rules.Clear()
	tcp, udp := false, false
	err = oleutil.ForEach(rules.ToIDispatch(), func(item *ole.VARIANT) error {
		defer item.Clear()
		rule := item.ToIDispatch()
		if rule == nil {
			return nil
		}
		get := func(name string) any {
			v, e := oleutil.GetProperty(rule, name)
			if e != nil {
				return nil
			}
			defer v.Clear()
			return v.Value()
		}
		app, _ := get("ApplicationName").(string)
		if !strings.EqualFold(app, exe) || get("Enabled") != true || get("Direction") != int32(1) || get("Action") != int32(1) || get("Profiles") != int32(0x7fffffff) {
			return nil
		}
		remote, _ := get("RemoteAddresses").(string)
		if get("LocalAddresses") != "*" || !(remote == "*" || strings.EqualFold(remote, "LocalSubnet")) {
			return nil
		}
		proto := get("Protocol")
		if proto == int32(256) {
			tcp, udp = true, true
			return nil
		}
		if get("LocalPorts") != "*" || get("RemotePorts") != "*" {
			return nil
		}
		tcp = tcp || proto == int32(6)
		udp = udp || proto == int32(17)
		return nil
	})
	if err != nil {
		return "unknown"
	}
	if !tcp || !udp {
		return "firewall"
	}
	return "healthy"
}
