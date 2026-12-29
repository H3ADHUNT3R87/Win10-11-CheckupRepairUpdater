//go:build windows

package main

import (
	"archive/zip"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode/utf16"
	"unsafe"
)

const (
	repoSlug       = "H3ADHUNT3R87/Win10-11-CheckupRepairUpdater"
	latestAPIURL   = "https://api.github.com/repos/" + repoSlug + "/releases/latest"
	fallbackZipURL = "https://github.com/" + repoSlug + "/releases/latest/download/Win11-CheckupRepair_latest.zip"
	appTitle       = "Win11 Checkup & Repair — Setup & Updater"
	appVersion     = "1.14.4"
)

var (
	user32   = syscall.NewLazyDLL("user32.dll")
	shell32  = syscall.NewLazyDLL("shell32.dll")
	ole32    = syscall.NewLazyDLL("ole32.dll")
	advapi32 = syscall.NewLazyDLL("advapi32.dll")
	kernel32 = syscall.NewLazyDLL("kernel32.dll")

	procMessageBoxW       = user32.NewProc("MessageBoxW")
	procEnumWindows       = user32.NewProc("EnumWindows")
	procIsWindowVisible   = user32.NewProc("IsWindowVisible")
	procIsIconic          = user32.NewProc("IsIconic")
	procGetWindowThreadID = user32.NewProc("GetWindowThreadProcessId")
	procGetWindowTextW    = user32.NewProc("GetWindowTextW")

	procShellExecuteW      = shell32.NewProc("ShellExecuteW")
	procSHBrowseForFolderW = shell32.NewProc("SHBrowseForFolderW")
	procSHGetPathFromIDW   = shell32.NewProc("SHGetPathFromIDListW")

	procCoInitializeEx = ole32.NewProc("CoInitializeEx")
	procCoTaskMemFree  = ole32.NewProc("CoTaskMemFree")

	procOpenProcessToken   = advapi32.NewProc("OpenProcessToken")
	procGetTokenInfo       = advapi32.NewProc("GetTokenInformation")
	procGetCurrentProcess  = kernel32.NewProc("GetCurrentProcess")
)

const (
	mbOK              = 0x00000000
	mbYesNo           = 0x00000004
	mbYesNoCancel     = 0x00000003
	mbIconError       = 0x00000010
	mbIconQuestion    = 0x00000020
	mbIconWarning     = 0x00000030
	mbIconInformation = 0x00000040
	mbTopMost         = 0x00040000

	idYes    = 6
	idNo     = 7
	idCancel = 2

	swShowNormal       = 1
	tokenQuery         = 0x0008
	tokenElevation     = 20
	bifReturnOnlyFSDir = 0x0001
	bifNewDialogStyle  = 0x0040
	createNoWindow     = 0x08000000
)

type browseInfoW struct {
	hwndOwner      uintptr
	pidlRoot       uintptr
	pszDisplayName *uint16
	lpszTitle      *uint16
	ulFlags        uint32
	lpfn           uintptr
	lParam         uintptr
	iImage         int32
}

type runningState struct {
	wasRunning      bool
	wasHiddenInTray bool
	detectedDir     string
	pids            map[int]bool
}

type releaseInfo struct {
	ok          bool
	tag         string
	version     string
	downloadURL string
	assetName   string
	errText     string
}

type ghRelease struct {
	TagName string `json:"tag_name"`
	Assets  []struct {
		Name               string `json:"name"`
		BrowserDownloadURL string `json:"browser_download_url"`
	} `json:"assets"`
}

func msgBox(text string, flags uint32) int {
	t, _ := syscall.UTF16PtrFromString(text)
	c, _ := syscall.UTF16PtrFromString(appTitle)
	ret, _, _ := procMessageBoxW.Call(0, uintptr(unsafe.Pointer(t)), uintptr(unsafe.Pointer(c)), uintptr(flags|mbTopMost))
	return int(ret)
}

func isAdmin() bool {
	var token syscall.Handle
	cur, _, _ := procGetCurrentProcess.Call()
	r1, _, _ := procOpenProcessToken.Call(cur, tokenQuery, uintptr(unsafe.Pointer(&token)))
	if r1 == 0 {
		return false
	}
	defer syscall.CloseHandle(token)
	var elevation uint32
	var retLen uint32
	r2, _, _ := procGetTokenInfo.Call(
		uintptr(token),
		tokenElevation,
		uintptr(unsafe.Pointer(&elevation)),
		unsafe.Sizeof(elevation),
		uintptr(unsafe.Pointer(&retLen)),
	)
	return r2 != 0 && elevation != 0
}

func elevateSelf() bool {
	exe, err := os.Executable()
	if err != nil {
		return false
	}
	dir := filepath.Dir(exe)
	verb, _ := syscall.UTF16PtrFromString("runas")
	file, _ := syscall.UTF16PtrFromString(exe)
	wd, _ := syscall.UTF16PtrFromString(dir)
	var argsPtr *uint16
	if len(os.Args) > 1 {
		joined := strings.Join(os.Args[1:], " ")
		argsPtr, _ = syscall.UTF16PtrFromString(joined)
	}
	ret, _, _ := procShellExecuteW.Call(
		0,
		uintptr(unsafe.Pointer(verb)),
		uintptr(unsafe.Pointer(file)),
		uintptr(unsafe.Pointer(argsPtr)),
		uintptr(unsafe.Pointer(wd)),
		swShowNormal,
	)
	return ret > 32
}

func browseFolder(title string) string {
	procCoInitializeEx.Call(0, 0x2) // COINIT_APARTMENTTHREADED
	t, _ := syscall.UTF16PtrFromString(title)
	dispBuf := make([]uint16, 260)
	bi := browseInfoW{
		pszDisplayName: &dispBuf[0],
		lpszTitle:      t,
		ulFlags:        bifReturnOnlyFSDir | bifNewDialogStyle,
	}
	pidl, _, _ := procSHBrowseForFolderW.Call(uintptr(unsafe.Pointer(&bi)))
	if pidl == 0 {
		return ""
	}
	defer procCoTaskMemFree.Call(pidl)
	pathBuf := make([]uint16, 1024)
	ok, _, _ := procSHGetPathFromIDW.Call(pidl, uintptr(unsafe.Pointer(&pathBuf[0])))
	if ok == 0 {
		return ""
	}
	return syscall.UTF16ToString(pathBuf)
}

func encodePSCommand(script string) string {
	u16 := utf16.Encode([]rune(script))
	b := make([]byte, len(u16)*2)
	for i, v := range u16 {
		binary.LittleEndian.PutUint16(b[i*2:], v)
	}
	return base64.StdEncoding.EncodeToString(b)
}

func runPSHidden(script string, extraEnv map[string]string) string {
	enc := encodePSCommand(script)
	cmd := exec.Command("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-EncodedCommand", enc)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
	if len(extraEnv) > 0 {
		env := os.Environ()
		for k, v := range extraEnv {
			env = append(env, k+"="+v)
		}
		cmd.Env = env
	}
	out, err := cmd.Output()
	if err != nil && len(out) == 0 {
		return ""
	}
	return string(out)
}

func detectRunningState(targetDir string) runningState {
	st := runningState{pids: map[int]bool{}}
	filter := ""
	if targetDir != "" {
		filter = filepath.Clean(filepath.Join(targetDir, "Win11CheckupRepair.ps1"))
	}
	ps := `
$sp = $env:WIN11CR_SETUP_FILTER
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
  $cmd = [string]$_.CommandLine
  if ($cmd -and $cmd.IndexOf('Win11CheckupRepair.ps1', [StringComparison]::OrdinalIgnoreCase) -ge 0) {
    if (-not $sp -or $cmd.IndexOf($sp, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
      $m = [regex]::Match($cmd, '([A-Za-z]:\\[^"\r\n]*Win11CheckupRepair\.ps1)', 'IgnoreCase')
      $d = if ($m.Success) { Split-Path -Parent $m.Groups[1].Value } else { '' }
      Write-Output ($_.ProcessId.ToString() + '|' + $d)
    }
  }
}`
	out := runPSHidden(ps, map[string]string{"WIN11CR_SETUP_FILTER": filter})
	for _, line := range strings.Split(out, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		parts := strings.SplitN(line, "|", 2)
		pid, err := strconv.Atoi(strings.TrimSpace(parts[0]))
		if err == nil && pid > 0 {
			st.wasRunning = true
			st.pids[pid] = true
			if len(parts) > 1 && st.detectedDir == "" && strings.TrimSpace(parts[1]) != "" {
				st.detectedDir = strings.TrimSpace(parts[1])
			}
		}
	}

	if st.wasRunning {
		foundVisible := false
		cb := syscall.NewCallback(func(hWnd uintptr, lParam uintptr) uintptr {
			var wp uint32
			procGetWindowThreadID.Call(hWnd, uintptr(unsafe.Pointer(&wp)))
			if st.pids[int(wp)] {
				vis, _, _ := procIsWindowVisible.Call(hWnd)
				ico, _, _ := procIsIconic.Call(hWnd)
				if vis != 0 && ico == 0 {
					buf := make([]uint16, 256)
					procGetWindowTextW.Call(hWnd, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
					title := syscall.UTF16ToString(buf)
					if strings.Contains(strings.ToLower(title), "checkup") {
						foundVisible = true
						return 0
					}
				}
			}
			return 1
		})
		procEnumWindows.Call(cb, 0)
		st.wasHiddenInTray = !foundVisible
	}
	return st
}

func detectExistingInstallDir(rs runningState) string {
	var cands []string
	if exe, err := os.Executable(); err == nil {
		cands = append(cands, filepath.Dir(exe))
	}
	if rs.detectedDir != "" {
		cands = append(cands, rs.detectedDir)
	}
	ps := `
foreach ($n in 'Win11CheckupRepair_TrayStart','Win11CheckupRepair_Auto') {
  $t = Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue
  if ($t -and $t.Actions) {
    foreach ($a in $t.Actions) {
      if ($a.WorkingDirectory) { Write-Output $a.WorkingDirectory }
      if ($a.Execute -and (Test-Path -LiteralPath $a.Execute)) { Write-Output (Split-Path -Parent $a.Execute) }
    }
  }
}
$ws = New-Object -ComObject WScript.Shell
$dsk = [Environment]::GetFolderPath('Desktop')
Get-ChildItem -LiteralPath $dsk -Filter '*Checkup*.lnk' -ErrorAction SilentlyContinue | ForEach-Object {
  $s = $ws.CreateShortcut($_.FullName)
  if ($s.WorkingDirectory) { Write-Output $s.WorkingDirectory }
  if ($s.TargetPath) { Write-Output (Split-Path -Parent $s.TargetPath) }
}`
	out := runPSHidden(ps, nil)
	for _, line := range strings.Split(out, "\n") {
		line = strings.TrimSpace(line)
		if line != "" {
			cands = append(cands, line)
		}
	}
	if lad := os.Getenv("LOCALAPPDATA"); lad != "" {
		cands = append(cands, filepath.Join(lad, "Programs", "Win11-CheckupRepair"))
	}
	if up := os.Getenv("USERPROFILE"); up != "" {
		cands = append(cands, filepath.Join(up, "Desktop", "Win11-CheckupRepair"))
	}
	cands = append(cands, `C:\Tools\Win11-CheckupRepair`, `C:\Win11-CheckupRepair`)

	for _, raw := range cands {
		clean := filepath.Clean(strings.Trim(strings.TrimSpace(raw), `"`))
		if clean == "" || clean == "." {
			continue
		}
		if fileExists(filepath.Join(clean, "Win11CheckupRepair.ps1")) {
			return clean
		}
	}
	return ""
}

func fileExists(p string) bool {
	st, err := os.Stat(p)
	return err == nil && !st.IsDir()
}

func readLocalVersion(dir string) string {
	b, err := os.ReadFile(filepath.Join(dir, "Win11CheckupRepair.ps1"))
	if err != nil {
		return ""
	}
	txt := string(b)
	if m := regexp.MustCompile(`\$script:SuiteVersion\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"`).FindStringSubmatch(txt); len(m) == 2 {
		return m[1]
	}
	if m := regexp.MustCompile(`Repair Suite v([0-9]+\.[0-9]+\.[0-9]+)`).FindStringSubmatch(txt); len(m) == 2 {
		return m[1]
	}
	return ""
}

func fetchLatestRelease() releaseInfo {
	var ri releaseInfo
	client := &http.Client{Timeout: 10 * time.Second}
	req, err := http.NewRequest("GET", latestAPIURL, nil)
	if err != nil {
		ri.errText = err.Error()
		return ri
	}
	req.Header.Set("User-Agent", "Win11-CheckupRepair-Setup/"+appVersion)
	req.Header.Set("Accept", "application/vnd.github+json")

	resp, err := client.Do(req)
	if err != nil {
		ri.errText = err.Error()
		return ri
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		ri.errText = fmt.Sprintf("HTTP %d", resp.StatusCode)
		return ri
	}
	var rel ghRelease
	if err := json.NewDecoder(resp.Body).Decode(&rel); err != nil {
		ri.errText = err.Error()
		return ri
	}
	ri.tag = rel.TagName
	ri.version = strings.TrimLeft(rel.TagName, "vV")
	verRe := regexp.MustCompile(`(?i)^Win11-CheckupRepair_v.*\.zip$`)
	fallbackU, fallbackN := "", ""
	for _, a := range rel.Assets {
		if verRe.MatchString(a.Name) {
			ri.downloadURL = a.BrowserDownloadURL
			ri.assetName = a.Name
			break
		}
		if fallbackU == "" && strings.HasSuffix(strings.ToLower(a.Name), ".zip") {
			fallbackU = a.BrowserDownloadURL
			fallbackN = a.Name
		}
	}
	if ri.downloadURL == "" && fallbackU != "" {
		ri.downloadURL = fallbackU
		ri.assetName = fallbackN
	}
	if ri.downloadURL != "" {
		ri.ok = true
	} else {
		ri.errText = "Kein ZIP-Asset im Release gefunden."
	}
	return ri
}

func downloadFile(url, dest string) error {
	client := &http.Client{Timeout: 120 * time.Second}
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "Win11-CheckupRepair-Setup/"+appVersion)
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("Download fehlgeschlagen (HTTP %d)", resp.StatusCode)
	}
	f, err := os.Create(dest)
	if err != nil {
		return err
	}
	defer f.Close()
	n, err := io.Copy(f, resp.Body)
	if err != nil {
		return err
	}
	if n < 10000 {
		return fmt.Errorf("Heruntergeladene Datei ist zu klein (%d Bytes)", n)
	}
	return nil
}

func findLocalZipNearExe() string {
	exe, err := os.Executable()
	if err != nil {
		return ""
	}
	dir := filepath.Dir(exe)
	entries, err := os.ReadDir(dir)
	if err != nil {
		return ""
	}
	var hits []string
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		nl := strings.ToLower(e.Name())
		if strings.HasPrefix(nl, "win11-checkuprepair") && strings.HasSuffix(nl, ".zip") {
			hits = append(hits, filepath.Join(dir, e.Name()))
		}
	}
	if len(hits) == 0 {
		return ""
	}
	sort.Strings(hits)
	return hits[len(hits)-1]
}

func stopRunningSuiteInstances(targetDir string) {
	scriptPath := filepath.Clean(filepath.Join(targetDir, "Win11CheckupRepair.ps1"))
	exePath := filepath.Clean(filepath.Join(targetDir, "Win11CheckupRepair.exe"))
	ps := `
$exe = $env:WIN11CR_EXE_PATH
Get-Process -Name 'Win11CheckupRepair' -ErrorAction SilentlyContinue | ForEach-Object {
  try {
    if (-not $_.Path -or [String]::Equals($_.Path, $exe, [StringComparison]::OrdinalIgnoreCase)) {
      $null = $_.CloseMainWindow()
      if (-not $_.WaitForExit(1500)) { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
    }
  } catch { }
}
$sp = $env:WIN11CR_SCRIPT_PATH
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($sp, [StringComparison]::OrdinalIgnoreCase) -ge 0 } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }`
	runPSHidden(ps, map[string]string{
		"WIN11CR_SCRIPT_PATH": scriptPath,
		"WIN11CR_EXE_PATH":    exePath,
	})
}

func isFileLocked(path string) bool {
	if !fileExists(path) {
		return false
	}
	f, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		return true
	}
	f.Close()
	return false
}

func shouldSkipRel(rel string, selfName string) bool {
	norm := strings.ReplaceAll(strings.TrimLeft(rel, `/\`), `/`, `\`)
	parts := strings.Split(norm, `\`)
	if len(parts) == 0 || norm == "" {
		return true
	}
	top := strings.ToLower(parts[0])
	if top == "config" || top == "reports" || top == "_update_backup" {
		return true
	}
	base := strings.ToLower(filepath.Base(norm))
	if selfName != "" && base == strings.ToLower(selfName) {
		return true
	}
	if base == "win11checkuprepair_setup.exe" {
		return true
	}
	ext := strings.ToLower(filepath.Ext(base))
	return ext == ".zip" || ext == ".lnk"
}

func copyFile(src, dst string) error {
	if err := os.MkdirAll(filepath.Dir(dst), 0755); err != nil {
		return err
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	defer out.Close()
	_, err = io.Copy(out, in)
	return err
}

func extractZipPreserve(zipPath, targetDir, selfName string) (int, int, string, error) {
	r, err := zip.OpenReader(zipPath)
	if err != nil {
		return 0, 0, "", err
	}
	defer r.Close()

	// Prüfen, ob alle Dateien unter einem einzelnen Top-Ordner (z. B. Win11-CheckupRepair/) liegen
	topSet := map[string]bool{}
	for _, f := range r.File {
		name := strings.ReplaceAll(strings.TrimLeft(f.Name, `/\`), `\`, `/`)
		if name == "" {
			continue
		}
		seg := strings.SplitN(name, "/", 2)[0]
		topSet[seg] = true
	}
	stripPrefix := ""
	if len(topSet) == 1 {
		for k := range topSet {
			stripPrefix = k + "/"
		}
	}

	backupDir := filepath.Join(targetDir, "_update_backup", time.Now().Format("2006-01-02_15-04-05"))
	backupUsed := false
	copied, skipped := 0, 0
	cleanTarget := filepath.Clean(targetDir) + string(os.PathSeparator)

	for _, f := range r.File {
		if f.FileInfo().IsDir() {
			continue
		}
		name := strings.ReplaceAll(strings.TrimLeft(f.Name, `/\`), `\`, `/`)
		if stripPrefix != "" && strings.HasPrefix(name, stripPrefix) {
			name = strings.TrimPrefix(name, stripPrefix)
		}
		if name == "" || strings.Contains(name, "..") {
			continue
		}
		if shouldSkipRel(name, selfName) {
			skipped++
			continue
		}
		dst := filepath.Clean(filepath.Join(targetDir, filepath.FromSlash(name)))
		if !strings.HasPrefix(strings.ToLower(dst), strings.ToLower(cleanTarget)) {
			continue
		}
		if fileExists(dst) {
			bkp := filepath.Join(backupDir, filepath.FromSlash(name))
			_ = copyFile(dst, bkp)
			backupUsed = true
		}
		if err := os.MkdirAll(filepath.Dir(dst), 0755); err != nil {
			return copied, skipped, "", err
		}
		rc, err := f.Open()
		if err != nil {
			return copied, skipped, "", err
		}
		out, err := os.Create(dst)
		if err != nil {
			rc.Close()
			return copied, skipped, "", err
		}
		_, err = io.Copy(out, rc)
		out.Close()
		rc.Close()
		if err != nil {
			return copied, skipped, "", err
		}
		copied++
	}
	if !backupUsed {
		backupDir = ""
	}
	return copied, skipped, backupDir, nil
}

func findCSC() string {
	win := os.Getenv("SystemRoot")
	if win == "" {
		win = `C:\Windows`
	}
	p64 := filepath.Join(win, `Microsoft.NET\Framework64\v4.0.30319\csc.exe`)
	if fileExists(p64) {
		return p64
	}
	p32 := filepath.Join(win, `Microsoft.NET\Framework\v4.0.30319\csc.exe`)
	if fileExists(p32) {
		return p32
	}
	return ""
}

func compileCS(csc, outExe, csFile, icoFile, manFile string, refs []string) bool {
	if !fileExists(csFile) || !fileExists(icoFile) || !fileExists(manFile) {
		return false
	}
	args := []string{
		"/nologo", "/target:winexe", "/optimize+", "/codepage:65001",
		"/out:" + outExe,
		"/win32icon:" + icoFile,
		"/win32manifest:" + manFile,
	}
	for _, ref := range refs {
		if ref != "" {
			args = append(args, "/r:"+ref)
		}
	}
	args = append(args, csFile)
	cmd := exec.Command(csc, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
	return cmd.Run() == nil
}

func main() {
	// 1) Admin-Rechte sicherstellen (nötig für Autostart-Task & sauberes Schließen erhöhter Instanzen)
	if !isAdmin() {
		if elevateSelf() {
			return
		}
		msgBox("Administratorrechte wurden abgelehnt.\nSetup kann ohne Adminrechte nicht fortfahren.", mbOK|mbIconWarning)
		return
	}

	// 2) Laufstatus, vorhandene Installation & neuestes GitHub-Release parallel/schnell ermitteln
	selfExe, _ := os.Executable()
	selfName := filepath.Base(selfExe)
	rs := detectRunningState("")
	detectedDir := detectExistingInstallDir(rs)
	if detectedDir != "" {
		rs = detectRunningState(detectedDir)
	}
	rel := fetchLatestRelease()
	remoteTxt := "nicht erreichbar (Fallback/lokale ZIP)"
	if rel.ok {
		remoteTxt = rel.tag + " (" + rel.assetName + ")"
	}

	// 3) Zielordner klären
	targetDir := ""
	isUpdate := false
	localVer := ""
	if detectedDir != "" {
		localVer = readLocalVersion(detectedDir)
		lvTxt := "unbekannt"
		if localVer != "" {
			lvTxt = "v" + localVer
		}
		stateTxt := "läuft aktuell nicht"
		if rs.wasRunning {
			if rs.wasHiddenInTray {
				stateTxt = "läuft minimiert im System-Tray (wird kurz geschlossen & im Tray neu gestartet)"
			} else {
				stateTxt = "läuft als offenes Fenster (wird kurz geschlossen & offen neu gestartet)"
			}
		}
		prompt := fmt.Sprintf(
			"Vorhandene Installation gefunden!\n\n"+
				"• Ordner: %s\n"+
				"• Installiert: %s  →  GitHub: %s\n"+
				"• Status: %s\n\n"+
				"[Ja]        Hier aktualisieren (config\\ & Reports\\ bleiben erhalten)\n"+
				"[Nein]      Anderen Installationsordner wählen\n"+
				"[Abbrechen] Beenden",
			detectedDir, lvTxt, remoteTxt, stateTxt,
		)
		res := msgBox(prompt, mbYesNoCancel|mbIconQuestion)
		if res == idCancel {
			return
		}
		if res == idYes {
			targetDir = detectedDir
			isUpdate = true
		}
	}

	if targetDir == "" {
		defDir := filepath.Join(os.Getenv("LOCALAPPDATA"), "Programs", "Win11-CheckupRepair")
		if detectedDir == "" {
			q := fmt.Sprintf(
				"Keine vorhandene Installation gefunden.\n\n"+
					"• Neueste GitHub-Version: %s\n"+
					"• Vorschlag: %s\n\n"+
					"[Ja]        In diesen Standard-Ordner installieren\n"+
					"[Nein]      Eigenen Ordner auswählen\n"+
					"[Abbrechen] Beenden",
				remoteTxt, defDir,
			)
			res := msgBox(q, mbYesNoCancel|mbIconQuestion)
			if res == idCancel {
				return
			}
			if res == idYes {
				targetDir = defDir
			}
		}
		if targetDir == "" {
			picked := browseFolder("Zielordner für Win11 Checkup & Repair auswählen:")
			if picked == "" {
				return
			}
			if !fileExists(filepath.Join(picked, "Win11CheckupRepair.ps1")) {
				sub := filepath.Join(picked, "Win11-CheckupRepair")
				if fileExists(filepath.Join(sub, "Win11CheckupRepair.ps1")) {
					picked = sub
				} else if !strings.EqualFold(filepath.Base(picked), "Win11-CheckupRepair") {
					picked = sub
				}
			}
			targetDir = picked
		}
		isUpdate = fileExists(filepath.Join(targetDir, "Win11CheckupRepair.ps1"))
		if isUpdate {
			rs = detectRunningState(targetDir)
		}
	}

	// 4) ZIP herunterladen (oder lokale ZIP daneben als Offline-Fallback nutzen)
	tmpZip := filepath.Join(os.TempDir(), fmt.Sprintf("Win11CR_Setup_%d.zip", time.Now().UnixNano()))
	defer os.Remove(tmpZip)

	var dlErr error
	if rel.ok && rel.downloadURL != "" {
		dlErr = downloadFile(rel.downloadURL, tmpZip)
	} else {
		dlErr = downloadFile(fallbackZipURL, tmpZip)
	}
	if dlErr != nil {
		localZip := findLocalZipNearExe()
		if localZip != "" {
			if err := copyFile(localZip, tmpZip); err != nil {
				msgBox("Download fehlgeschlagen und lokale ZIP konnte nicht gelesen werden:\n\n"+dlErr.Error(), mbOK|mbIconError)
				return
			}
		} else {
			msgBox("Die neueste Version konnte nicht von GitHub geladen werden:\n\n"+dlErr.Error(), mbOK|mbIconError)
			return
		}
	}

	// 5) Laufende Instanz sauber schließen (Launcher + passende PowerShell-GUI im Tray/Fenster)
	if rs.wasRunning {
		stopRunningSuiteInstances(targetDir)
	} else {
		stopRunningSuiteInstances(targetDir)
	}
	targetExe := filepath.Join(targetDir, "Win11CheckupRepair.exe")
	for i := 0; i < 12 && isFileLocked(targetExe); i++ {
		time.Sleep(400 * time.Millisecond)
	}

	// 6) Dateien entpacken & einspielen (config\, Reports\, _update_backup\ bleiben unberührt!)
	if err := os.MkdirAll(targetDir, 0755); err != nil {
		msgBox("Zielordner konnte nicht erstellt werden:\n\n"+err.Error(), mbOK|mbIconError)
		return
	}
	copied, skipped, bkpDir, err := extractZipPreserve(tmpZip, targetDir, selfName)
	if err != nil {
		msgBox("Entpacken fehlgeschlagen:\n\n"+err.Error(), mbOK|mbIconError)
		return
	}

	// 7) Alle 3 lokalen EXEs frisch kompilieren (Win11CheckupRepair.exe, Updater.exe, Uninstall.exe)
	csc := findCSC()
	var built []string
	if csc != "" {
		cscDir := filepath.Dir(csc)
		ico := filepath.Join(targetDir, `exe_builder\app.ico`)
		man := filepath.Join(targetDir, `exe_builder\app.manifest`)
		if compileCS(csc, targetExe, filepath.Join(targetDir, `exe_builder\Launcher.cs`), ico, man, []string{"System.Windows.Forms.dll", "System.dll"}) {
			built = append(built, "Win11CheckupRepair.exe")
		}
		if compileCS(csc, filepath.Join(targetDir, "Updater.exe"), filepath.Join(targetDir, `exe_builder\Updater.cs`), ico, man, []string{"System.Windows.Forms.dll", "System.dll", filepath.Join(cscDir, "System.IO.Compression.FileSystem.dll"), filepath.Join(cscDir, "System.IO.Compression.dll")}) {
			built = append(built, "Updater.exe")
		}
		if compileCS(csc, filepath.Join(targetDir, "Uninstall.exe"), filepath.Join(targetDir, `exe_builder\Uninstaller.cs`), ico, man, []string{"System.Windows.Forms.dll", "System.Drawing.dll", "System.dll"}) {
			built = append(built, "Uninstall.exe")
		}
	}

	// 8) Bei Neuinstallation: optional Desktop-Verknüpfung & Tray-Autostart anbieten
	extraNote := ""
	if !isUpdate && fileExists(targetExe) {
		rOpt := msgBox("Desktop-Verknüpfung & Autostart minimiert im System-Tray gleich mit einrichten?", mbYesNo|mbIconQuestion)
		if rOpt == idYes {
			psSetup := `
$ws = New-Object -ComObject WScript.Shell
$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Win11 Checkup & Repair.lnk'
$s = $ws.CreateShortcut($lnk)
$s.TargetPath = $env:WIN11CR_EXE
$s.WorkingDirectory = $env:WIN11CR_DIR
$s.IconLocation = ($env:WIN11CR_EXE + ',0')
$s.Description = 'Windows 11 Checkup & Repair Suite'
$s.Save()
$u = "$env:USERDOMAIN\$env:USERNAME"
$a = New-ScheduledTaskAction -Execute $env:WIN11CR_EXE -Argument '-StartMinimized' -WorkingDirectory $env:WIN11CR_DIR
$tr = New-ScheduledTaskTrigger -AtLogOn -User $u
$tr.Delay = 'PT10S'
$p = New-ScheduledTaskPrincipal -UserId $u -LogonType Interactive -RunLevel Highest
$st = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'Win11CheckupRepair_TrayStart' -Action $a -Trigger $tr -Principal $p -Settings $st -Description 'Startet die Win11 Checkup & Repair Suite beim Windows-Login minimiert im Infobereich (Tray).' -Force | Out-Null`
			runPSHidden(psSetup, map[string]string{"WIN11CR_EXE": targetExe, "WIN11CR_DIR": targetDir})
			extraNote = "\n• Desktop-Verknüpfung & Tray-Autostart eingerichtet"
		}
	}

	// 9) Programm im vorherigen Zustand wieder starten!
	restartNote := "nicht gestartet"
	if fileExists(targetExe) {
		launchArgs := []string{}
		if rs.wasRunning {
			if rs.wasHiddenInTray {
				launchArgs = []string{"-StartMinimized"}
				restartNote = "minimiert im System-Tray (wie zuvor)"
			} else {
				restartNote = "als offenes Fenster (wie zuvor)"
			}
		} else if isUpdate {
			launchArgs = []string{"-StartMinimized"}
			restartNote = "minimiert im System-Tray"
		} else {
			restartNote = "als offenes Fenster (Erststart)"
		}
		cmd := exec.Command(targetExe, launchArgs...)
		cmd.Dir = targetDir
		if err := cmd.Start(); err != nil {
			restartNote = "Start fehlgeschlagen: " + err.Error()
		}
	}

	newVer := readLocalVersion(targetDir)
	builtTxt := "keine (bitte Build_EXE.bat starten)"
	if len(built) > 0 {
		builtTxt = strings.Join(built, ", ")
	}
	bkpTxt := ""
	if bkpDir != "" {
		bkpTxt = "\n• Backup: " + bkpDir
	}
	modeWord := "Installation"
	if isUpdate {
		modeWord = "Update"
	}
	msgBox(fmt.Sprintf(
		"%s erfolgreich abgeschlossen!\n\n"+
			"• Version: v%s\n"+
			"• Ordner: %s\n"+
			"• Dateien eingespielt: %d (geschützt/übersprungen: %d)\n"+
			"• EXEs erstellt: %s\n"+
			"• Programmstart: %s%s%s",
		modeWord, newVer, targetDir, copied, skipped, builtTxt, restartNote, bkpTxt, extraNote,
	), mbOK|mbIconInformation)
}
