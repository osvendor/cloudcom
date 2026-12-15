package tools

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"

	"github.com/breeze-rmm/agent/internal/aptenv"
	"github.com/breeze-rmm/agent/internal/procspawn"
)

type uninstallAttempt struct {
	command string
	args    []string
	// env is appended to the agent's environment for this attempt; nil
	// inherits it unchanged.
	env             []string
	run             func() ([]byte, error)
	installLocation string
}

// attemptCommand builds the command for one attempt. argv stays a slice;
// nothing goes through a shell.
func attemptCommand(ctx context.Context, attempt uninstallAttempt) *exec.Cmd {
	cmd := procspawn.CommandContext(ctx, attempt.command, attempt.args...)
	if attempt.env != nil {
		cmd.Env = append(os.Environ(), attempt.env...)
	}
	return cmd
}

// UserUninstallExec runs the exact MSI product-code command in the interactive
// user's session. Windows Installer can register a product for that user even
// when its Add/Remove Programs entry is in HKLM. SYSTEM then gets MSI 1605.
type UserUninstallExec func(string, []string, time.Duration) (string, string, int, error)

const (
	maxSoftwareNameLength    = 200
	maxSoftwareVersionLength = 100
)

var (
	invalidSoftwareNamePattern = regexp.MustCompile(`[\\/\x00\r\n']`)
	shellMetaPattern           = regexp.MustCompile("[;&|><`$'\"]")
	protectedLinuxPackageNames = map[string]struct{}{
		// Core OS
		"kernel":    {},
		"linux":     {},
		"systemd":   {},
		"glibc":     {},
		"libc6":     {},
		"coreutils": {},
		"bash":      {},
		"sudo":      {},
		"init":      {},
		// Package managers
		"apt":     {},
		"apt-get": {},
		"dpkg":    {},
		"rpm":     {},
		"yum":     {},
		"dnf":     {},
		"zypper":  {},
		"pacman":  {},
		// Bootloader
		"grub":         {},
		"grub2":        {},
		"grub-common":  {},
		"grub2-common": {},
		"grub-efi":     {},
		// Security-critical
		"openssl":        {},
		"openssh-server": {},
		"openssh-client": {},
		"libssl":         {},
		// Init/recovery
		"initramfs-tools": {},
		"dracut":          {},
		"systemd-sysv":    {},
	}
)

func validateSoftwareName(name string) error {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return fmt.Errorf("software name is required")
	}
	if len(trimmed) > maxSoftwareNameLength {
		return fmt.Errorf("software name exceeds %d characters", maxSoftwareNameLength)
	}
	if strings.Contains(trimmed, "..") {
		return fmt.Errorf("software name contains invalid traversal sequence")
	}
	if strings.HasPrefix(trimmed, "-") {
		return fmt.Errorf("software name must not start with '-'")
	}
	if invalidSoftwareNamePattern.MatchString(trimmed) || shellMetaPattern.MatchString(trimmed) {
		return fmt.Errorf("software name contains unsafe characters")
	}
	return nil
}

// validWingetPackageIDPattern mirrors the agent's patching.validWingetPkgID and
// the API's softwareActions packageId regex: a winget identifier such as
// "Mozilla.Firefox". Empty is allowed (the field is optional).
var validWingetPackageIDPattern = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9._-]*$`)

func validateSoftwarePackageID(packageID string) error {
	trimmed := strings.TrimSpace(packageID)
	if trimmed == "" {
		return nil
	}
	if len(trimmed) > 256 {
		return fmt.Errorf("software packageId exceeds 256 characters")
	}
	if !validWingetPackageIDPattern.MatchString(trimmed) {
		return fmt.Errorf("software packageId contains unsafe characters")
	}
	return nil
}

func validateSoftwareVersion(version string) error {
	trimmed := strings.TrimSpace(version)
	if trimmed == "" {
		return nil
	}
	if len(trimmed) > maxSoftwareVersionLength {
		return fmt.Errorf("software version exceeds %d characters", maxSoftwareVersionLength)
	}
	if strings.HasPrefix(trimmed, "-") {
		return fmt.Errorf("software version must not start with '-'")
	}
	if strings.Contains(trimmed, "..") {
		return fmt.Errorf("software version contains invalid traversal sequence")
	}
	if invalidSoftwareNamePattern.MatchString(trimmed) || shellMetaPattern.MatchString(trimmed) {
		return fmt.Errorf("software version contains unsafe characters")
	}
	return nil
}

// UninstallSoftware removes software by name using platform-native uninstall methods.
func UninstallSoftware(payload map[string]any) CommandResult {
	return UninstallSoftwareWithUserExec(payload, nil)
}

// UninstallSoftwareWithUserExec additionally supports per-user Windows MSI
// products when the caller has an authenticated user-helper session.
func UninstallSoftwareWithUserExec(payload map[string]any, userExec UserUninstallExec) CommandResult {
	startTime := time.Now()

	name := strings.TrimSpace(GetPayloadString(payload, "name", ""))
	version := strings.TrimSpace(GetPayloadString(payload, "version", ""))

	if err := validateSoftwareName(name); err != nil {
		return NewErrorResult(err, time.Since(startTime).Milliseconds())
	}
	if err := validateSoftwareVersion(version); err != nil {
		return NewErrorResult(err, time.Since(startTime).Milliseconds())
	}

	if err := uninstallSoftwareOS(name, version, userExec); err != nil {
		return NewErrorResult(err, time.Since(startTime).Milliseconds())
	}

	result := map[string]any{
		"name":    name,
		"version": version,
		"action":  "uninstall",
		"success": true,
	}

	return NewSuccessResult(result, time.Since(startTime).Milliseconds())
}

func uninstallSoftwareOS(name, version string, userExec UserUninstallExec) error {
	switch runtime.GOOS {
	case "windows":
		return uninstallSoftwareWindows(name, version, userExec)
	case "darwin":
		return uninstallSoftwareMacOS(name)
	case "linux":
		return uninstallSoftwareLinux(name)
	default:
		return fmt.Errorf("software uninstall unsupported on %s", runtime.GOOS)
	}
}

func uninstallSoftwareWindows(name, version string, userExecutors ...UserUninstallExec) error {
	var userExec UserUninstallExec
	if len(userExecutors) > 0 {
		userExec = userExecutors[0]
	}
	// Resolve winget once for all attempts: under the SYSTEM service the
	// per-user "winget" PATH alias doesn't exist (see resolveWingetCommand).
	wingetCmd := resolveWingetCommand()
	attempts := make([]uninstallAttempt, 0, 4)
	// winget can find an MSI entry yet invoke a stale product identifier and
	// fail with 1605. The software inventory already carries the registered
	// UninstallString. Accept only an exact name/version match and a bare MSI
	// product GUID, then invoke msiexec ourselves without executing registry
	// command text or a shell. This also works on Windows 11 without wmic.
	msiAttempt, err := windowsMSIUninstallAttempt(name, version)
	if err != nil {
		return err
	}
	if msiAttempt != nil {
		attempts = append(attempts, *msiAttempt)
		if userExec != nil {
			args := append([]string(nil), msiAttempt.args...)
			attempts = append(attempts, uninstallAttempt{
				command: "msiexec.exe (logged-in user)",
				args:    args,
				run: func() ([]byte, error) {
					stdout, stderr, code, err := userExec("msiexec.exe", args, 10*time.Minute)
					output := []byte(strings.TrimSpace(stdout + "\n" + stderr))
					if err != nil {
						return output, err
					}
					if code != 0 {
						return output, fmt.Errorf("exit status %d", code)
					}
					return output, nil
				},
			})
		}
	}
	if version != "" {
		attempts = append(attempts, uninstallAttempt{
			command: wingetCmd,
			args: []string{
				"uninstall", "--name", name, "--version", version,
				"--silent", "--accept-source-agreements", "--disable-interactivity",
			},
		})
	}
	attempts = append(attempts, uninstallAttempt{
		command: wingetCmd,
		args: []string{
			"uninstall", "--name", name,
			"--silent", "--accept-source-agreements", "--disable-interactivity",
		},
	})

	if attemptsErr := runUninstallAttempts(name, attempts); attemptsErr != nil {
		// Windows 11 no longer ships wmic. Use the upstream machine-wide
		// registry fallback, with validated MSI GUIDs or trusted quiet commands.
		if regErr := uninstallViaRegistryEntries(name, version); regErr != nil {
			return fmt.Errorf("%w; registry fallback: %v", attemptsErr, regErr)
		}
		// Registry-key disappearance is independent removal evidence when the
		// inventory collector cannot run; a positive inventory match still fails.
		stillPresent, verifyErr := uninstallVerifyStillPresent(name)
		if verifyErr == nil && stillPresent {
			return fmt.Errorf("removed the machine-wide Uninstall entries for %q, but it is still present in this device's software inventory", name)
		}
	}

	if msiAttempt != nil {
		return verifyWindowsMSIExecutableRemoved(name, msiAttempt.installLocation)
	}
	return nil
}

// An MSI may return 0 and remove its registration while leaving the actual
// executable behind (observed with a per-user Blender MSI under Program Files).
// Only check the obvious name.exe at the registered install location; other
// remaining files may intentionally be user data and are not a failure.
func verifyWindowsMSIExecutableRemoved(name, installLocation string) error {
	if installLocation == "" || !filepath.IsAbs(installLocation) {
		return nil
	}
	base := strings.ToLower(strings.ReplaceAll(name, " ", "")) + ".exe"
	path := filepath.Join(installLocation, base)
	if _, err := os.Stat(path); err == nil {
		return fmt.Errorf("installer removed %q registration but its executable remains at %s", name, path)
	} else if !os.IsNotExist(err) {
		return fmt.Errorf("could not verify %q executable removal at %s: %w", name, path, err)
	}
	return nil
}

var inventoryMSIProductCodePattern = regexp.MustCompile(`(?i)^/[xi]\s*(\{[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\})(?:\s|$)`)

// msiProductCode extracts a GUID only from a standard msiexec uninstall
// registration. Arguments after the GUID are deliberately ignored.
func msiProductCode(uninstallString string) string {
	command := strings.TrimSpace(uninstallString)
	if command == "" {
		return ""
	}
	var executable, args string
	if strings.HasPrefix(command, `"`) {
		end := strings.Index(command[1:], `"`)
		if end < 0 {
			return ""
		}
		executable = command[1 : end+1]
		args = strings.TrimSpace(command[end+2:])
	} else {
		fields := strings.Fields(command)
		if len(fields) < 2 {
			return ""
		}
		executable = fields[0]
		args = strings.TrimSpace(command[len(executable):])
	}
	base := filepath.Base(strings.ReplaceAll(executable, `\`, `/`))
	if !strings.EqualFold(base, "msiexec.exe") && !strings.EqualFold(base, "msiexec") {
		return ""
	}
	match := inventoryMSIProductCodePattern.FindStringSubmatch(args)
	if len(match) != 2 {
		return ""
	}
	return strings.ToUpper(match[1])
}

func windowsMSIUninstallAttempt(name, version string) (*uninstallAttempt, error) {
	items, err := softwareInventoryFn()
	if err != nil {
		// The other providers can still be tried; their post-condition check
		// will fail closed if inventory remains unavailable.
		return nil, nil
	}
	codes := make(map[string]struct{})
	for _, item := range items {
		if !strings.EqualFold(strings.TrimSpace(item.Name), name) ||
			(version != "" && !strings.EqualFold(strings.TrimSpace(item.Version), version)) {
			continue
		}
		if code := msiProductCode(item.UninstallString); code != "" {
			codes[code] = struct{}{}
		}
	}
	if len(codes) > 1 {
		return nil, fmt.Errorf("multiple MSI products match %q version %q; refusing an ambiguous uninstall", name, version)
	}
	for code := range codes {
		location := ""
		for _, item := range items {
			if strings.EqualFold(strings.TrimSpace(item.Name), name) &&
				(version == "" || strings.EqualFold(strings.TrimSpace(item.Version), version)) &&
				msiProductCode(item.UninstallString) == code {
				location = strings.TrimSpace(item.InstallLocation)
				break
			}
		}
		return &uninstallAttempt{command: "msiexec.exe", args: []string{"/x", code, "/qn", "/norestart"}, installLocation: location}, nil
	}
	return nil, nil
}

func safeMacOSApplicationPath(name string) (string, error) {
	baseName := strings.TrimSpace(strings.TrimSuffix(name, ".app"))
	if baseName == "" {
		return "", fmt.Errorf("software name is required")
	}
	if strings.Contains(baseName, "..") || strings.ContainsRune(baseName, '/') || strings.ContainsRune(baseName, '\\') {
		return "", fmt.Errorf("invalid application name")
	}

	appPath := filepath.Clean(filepath.Join("/Applications", baseName+".app"))
	if !strings.HasPrefix(appPath, "/Applications/") || appPath == "/Applications" {
		return "", fmt.Errorf("resolved application path is unsafe")
	}
	return appPath, nil
}

func uninstallSoftwareMacOS(name string) error {
	appPath, pathErr := safeMacOSApplicationPath(name)
	if pathErr != nil {
		return pathErr
	}

	var directRemoveErr error
	if info, statErr := os.Lstat(appPath); statErr == nil {
		if info.Mode()&os.ModeSymlink != 0 {
			return fmt.Errorf("refusing to remove symlink at %s", appPath)
		}
		if removeErr := os.RemoveAll(appPath); removeErr == nil {
			return nil
		} else {
			directRemoveErr = fmt.Errorf("os.RemoveAll(%s): %w", appPath, removeErr)
		}
	}

	attempts := []uninstallAttempt{
		{command: "brew", args: []string{"uninstall", "--cask", name}},
		{command: "brew", args: []string{"uninstall", name}},
	}

	pkgErr := runUninstallAttempts(name, attempts)
	if pkgErr == nil {
		return nil
	}
	if directRemoveErr != nil {
		return fmt.Errorf("%w; also tried direct removal: %v", pkgErr, directRemoveErr)
	}
	return pkgErr
}

func isProtectedLinuxPackage(name string) bool {
	normalized := strings.ToLower(strings.TrimSpace(name))
	if normalized == "" {
		return false
	}
	if strings.HasPrefix(normalized, "kernel-") || strings.HasPrefix(normalized, "linux-image-") || strings.HasPrefix(normalized, "linux-headers-") {
		return true
	}

	normalized = strings.TrimPrefix(normalized, "linux-image-")
	normalized = strings.TrimPrefix(normalized, "linux-headers-")
	normalized = strings.TrimPrefix(normalized, "kernel-")
	if _, blocked := protectedLinuxPackageNames[normalized]; blocked {
		return true
	}

	// Guard common critical package prefixes.
	return strings.HasPrefix(normalized, "systemd") || strings.HasPrefix(normalized, "kernel")
}

func uninstallSoftwareLinux(name string) error {
	if isProtectedLinuxPackage(name) {
		return fmt.Errorf("refusing to uninstall protected package %q", name)
	}

	if err := validateLinuxPackageTarget(name); err != nil {
		return err
	}
	return runUninstallAttempts(name, buildLinuxUninstallAttempts(name))
}

// validateLinuxPackageTarget rejects a name apt-get would not read literally.
// validateSoftwareName already refuses a leading "-"; a trailing "-" is apt's
// "remove this package" modifier even inside `install`, so "libc6-" sent as an
// update would remove libc6 (#13263).
func validateLinuxPackageTarget(name string) error {
	if strings.HasSuffix(strings.TrimSpace(name), "-") {
		return fmt.Errorf("invalid package name %q: must not end with '-'", name)
	}
	return nil
}

// aptGetLockWaitSeconds is how long an apt-get attempt waits for the dpkg
// lock (unattended-upgrades, another apt run) before failing.
const aptGetLockWaitSeconds = 300

// aptGetAttempt builds an apt-get mutation that cannot stop at a prompt
// (#13263): non-interactive debconf, a changed conffile keeps the admin's
// version, and a bounded wait for the dpkg lock. target is last and has been
// through validateSoftwareName, so it cannot be read as an option.
func aptGetAttempt(verb []string, target string) uninstallAttempt {
	args := []string{"-y"}
	args = append(args, aptenv.LockTimeoutOption(aptGetLockWaitSeconds)...)
	args = append(args, aptenv.ConffileOptions()...)
	args = append(args, verb...)
	args = append(args, target)
	return uninstallAttempt{command: "apt-get", args: args, env: aptenv.NoninteractiveEnv(nil)}
}

// buildLinuxUninstallAttempts returns the ordered package-manager attempts for
// a Linux uninstall.
func buildLinuxUninstallAttempts(name string) []uninstallAttempt {
	return []uninstallAttempt{
		aptGetAttempt([]string{"remove"}, name),
		{command: "dnf", args: []string{"remove", "-y", name}},
		{command: "yum", args: []string{"remove", "-y", name}},
		{command: "zypper", args: []string{"remove", "-y", name}},
		{command: "pacman", args: []string{"-R", "--noconfirm", name}},
	}
}

// providerNotFoundMarkers are the phrases an uninstall provider emits when it
// has no record of the requested package. They mean "*this tool* cannot see it"
// — NOT "the package is absent from the device". winget in particular indexes
// only a subset of Add/Remove Programs, and under the SYSTEM service account it
// cannot see per-user installs at all, so it answers
// "No installed package found matching input criteria." for plenty of software
// that is very much installed (#3592).
var providerNotFoundMarkers = []string{
	"not installed",
	"no package",
	"no installed package",
	"unknown package",
	"not found",
	// wmic's no-match message. It is emitted with EXIT CODE 0, which is why the
	// marker check runs on the success path too.
	"no instance(s) available",
}

func providerReportedNotFound(lowerOutput string) bool {
	for _, marker := range providerNotFoundMarkers {
		if strings.Contains(lowerOutput, marker) {
			return true
		}
	}
	return false
}

// Seams for tests. uninstallVerifyStillPresent is the post-condition check; see
// software_uninstall_verify.go.
var (
	uninstallLookPath   = exec.LookPath
	runUninstallCommand = func(attempt uninstallAttempt) ([]byte, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
		defer cancel()
		return attemptCommand(ctx, attempt).CombinedOutput()
	}
	uninstallVerifyStillPresent = softwareStillInstalled
)

// runUninstallAttempts walks the platform's uninstall providers in order and
// then VERIFIES the post-condition before reporting success.
//
// The verification is the point of this function, not a belt-and-braces extra.
// Before #3592 two separate paths returned nil without any evidence of removal:
//
//  1. `err == nil` from the provider. `wmic product where name='X' call
//     uninstall` exits 0 even when the WHERE clause matches nothing, so the
//     fallback attempt reported success unconditionally.
//  2. A provider "not found" message short-circuited the whole operation as
//     "already absent". Because winget is the FIRST attempt on Windows, any
//     software winget does not index made Breeze answer
//     `{"action":"uninstall","success":true}` with exit code 0 while never
//     running the wmic fallback and never touching the machine.
//
// Both produced a device_commands row that says the uninstall succeeded, after
// which the next genuinely-fresh inventory scan legitimately re-reports the
// software — the "stale entry survives a fresh scan" symptom in #3592.
//
// A provider that cannot see the package no longer ends the operation; it falls
// through to the next provider, and the inventory re-check below decides the
// outcome. Verification failing (collector error) is not treated as proof of
// either state — we fall back to the provider signals in that case.
func runUninstallAttempts(softwareName string, attempts []uninstallAttempt) error {
	errors := make([]string, 0, len(attempts))
	attempted := 0
	providerClaimedRemoval := false
	providerNotFoundCount := 0

	for _, attempt := range attempts {
		if attempt.run == nil {
			if _, err := uninstallLookPath(attempt.command); err != nil {
				continue
			}
		}

		attempted++
		var output []byte
		var err error
		if attempt.run != nil {
			output, err = attempt.run()
		} else {
			output, err = runUninstallCommand(attempt)
		}
		sanitizedOutput, outputTruncated := sanitizeUninstallOutput(string(output))
		lowerOutput := strings.ToLower(sanitizedOutput)

		// A zero exit code is not automatically a removal claim.
		// `wmic product where name='X' call uninstall` exits 0 and prints
		// "No Instance(s) Available." when the WHERE clause matches nothing, so
		// the no-match markers are checked here as well as on the failure path.
		// Otherwise that lie becomes the one signal still trusted when the
		// post-condition check is unavailable.
		if err == nil && !providerReportedNotFound(lowerOutput) {
			providerClaimedRemoval = true
			break
		}

		if providerReportedNotFound(lowerOutput) {
			providerNotFoundCount++
			continue
		}

		errLine := fmt.Sprintf("%s %v: %v (%s)", attempt.command, attempt.args, err, strings.TrimSpace(sanitizedOutput))
		if outputTruncated {
			errLine += " [output truncated]"
		}
		errors = append(errors, errLine)
	}

	if attempted == 0 {
		return fmt.Errorf("no supported uninstall command found on this endpoint for %q", softwareName)
	}

	joined, truncated := truncateStringBytes(strings.Join(errors, "; "), maxUninstallErrorBytes)
	if truncated {
		joined += " [error summary truncated]"
	}

	// Verification may only DOWNGRADE an unproven success to a failure. It must
	// never upgrade a hard provider error into a success, because "absent from
	// the inventory collector" is not always "absent from the device": the name
	// handed to an uninstall command does not always appear verbatim in the
	// collector's output (a brew cask token is "google-chrome" while
	// system_profiler reports "Google Chrome"). Letting a name the collector
	// simply cannot see convert a real apt/brew/msiexec failure into `nil` would
	// re-create the exact silent success this change exists to remove.
	if len(errors) > 0 && !providerClaimedRemoval {
		return fmt.Errorf("failed to uninstall %q after %d attempt(s): %s", softwareName, attempted, joined)
	}

	stillPresent, verifyErr := uninstallVerifyStillPresent(softwareName)
	if verifyErr != nil {
		// We could not look. A provider that actually exited 0 is still real
		// evidence something ran, so honour it. "No provider could even see the
		// package" is NOT evidence — accepting it here would restore the #3592
		// silent success behind a transient collector failure, which on macOS is
		// entirely reachable (a system_profiler hiccup during an uninstall of
		// software Homebrew does not manage).
		if providerClaimedRemoval {
			return nil
		}
		return fmt.Errorf("could not confirm %q was removed: no provider reported removing it (%d of %d attempted providers reported it as unknown) and this device's software inventory could not be read: %v", softwareName, providerNotFoundCount, attempted, verifyErr)
	}

	if !stillPresent {
		return nil
	}

	// Verified still installed — every "success" below this line would have been
	// a lie.
	if providerClaimedRemoval {
		return fmt.Errorf("uninstall command for %q reported success but it is still present in this device's software inventory (the uninstaller may have been silently blocked, or may require a reboot to finish)", softwareName)
	}
	return fmt.Errorf("no uninstall provider on this endpoint could locate %q (%d of %d attempted providers reported it as unknown), and it is still present in this device's software inventory", softwareName, providerNotFoundCount, attempted)
}
