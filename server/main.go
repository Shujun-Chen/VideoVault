// videovault-server — the Go side of VideoVault:
//   * PhotoKit bridge (cgo + Objective-C): data access only, called by the Rust CLI
//   * local web GUI server: runs the Rust CLI with --json and streams events to the
//     embedded TypeScript frontend
package main

/*
#cgo CFLAGS: -fobjc-arc
#cgo LDFLAGS: -framework Photos -framework CoreLocation -framework Foundation
#include <stdlib.h>
#include "photos.h"
*/
import "C"

import (
	"bufio"
	"embed"
	"encoding/json"
	"flag"
	"fmt"
	"io/fs"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unsafe"
)

//go:embed web/dist
var webFS embed.FS

func cstr(s string) *C.char { return C.CString(s) }

// emit prints the JSON returned by a bridge function and exits non-zero on ok=false.
func emit(c *C.char) {
	s := C.GoString(c)
	C.vv_free(c)
	fmt.Println(s)
	var probe struct {
		OK bool `json:"ok"`
	}
	if err := json.Unmarshal([]byte(s), &probe); err == nil && !probe.OK {
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: videovault-server <auth-status|auth-request|assets [--album NAME]|export-resource UUID TYPE PATH|import-spec SPEC|fetch UUIDS_JSON|delete UUIDS_JSON|serve [flags]>")
}

func bridgeMain(args []string) bool {
	switch args[0] {
	case "auth-status":
		emit(C.vv_auth_status())
	case "auth-request":
		emit(C.vv_auth_request())
	case "assets":
		album := ""
		if len(args) >= 3 && args[1] == "--album" {
			album = args[2]
		}
		if album == "" {
			emit(C.vv_assets(nil))
		} else {
			a := cstr(album)
			defer C.free(unsafe.Pointer(a))
			emit(C.vv_assets(a))
		}
	case "export-resource":
		if len(args) < 4 {
			usage()
			os.Exit(2)
		}
		t, err := strconv.Atoi(args[2])
		if err != nil {
			fmt.Fprintln(os.Stderr, "invalid resource type")
			os.Exit(2)
		}
		u, p := cstr(args[1]), cstr(args[3])
		defer C.free(unsafe.Pointer(u))
		defer C.free(unsafe.Pointer(p))
		emit(C.vv_export_resource(u, C.int(t), p))
	case "import-spec":
		if len(args) < 2 {
			usage()
			os.Exit(2)
		}
		p := cstr(args[1])
		defer C.free(unsafe.Pointer(p))
		emit(C.vv_import(p))
	case "fetch":
		if len(args) < 2 {
			usage()
			os.Exit(2)
		}
		p := cstr(args[1])
		defer C.free(unsafe.Pointer(p))
		emit(C.vv_fetch(p))
	case "delete":
		if len(args) < 2 {
			usage()
			os.Exit(2)
		}
		p := cstr(args[1])
		defer C.free(unsafe.Pointer(p))
		emit(C.vv_delete(p))
	default:
		return false
	}
	return true
}

// ---------------------------------------------------------------- web GUI ----

type job struct {
	mu       sync.Mutex
	events   []json.RawMessage
	text     []string
	done     bool
	exitCode int
	err      string
}

type jobRequest struct {
	Command       string   `json:"command"`
	Dir           string   `json:"dir"`
	Album         string   `json:"album"`
	From          string   `json:"from"`
	To            string   `json:"to"`
	Favorites     bool     `json:"favorites"`
	Limit         int      `json:"limit"`
	ExcludeDays   int      `json:"excludeDays"`
	Version       string   `json:"version"`
	NoDedup       bool     `json:"noDedup"`
	DryRun        bool     `json:"dryRun"`
	Confirm       bool     `json:"confirm"`
	IncludeShared bool     `json:"includeShared"`
	Names         []string `json:"names"`
}

func buildArgs(req jobRequest) ([]string, error) {
	d := strings.TrimSpace(req.Dir)
	args := []string{}
	switch req.Command {
	case "list":
		args = []string{"list", "--json"}
		if req.Album != "" {
			args = append(args, "--album", req.Album)
		}
	case "export":
		if d == "" {
			return nil, fmt.Errorf("请填写输出目录")
		}
		args = []string{"export", d, "--json"}
		if req.Album != "" {
			args = append(args, "--album", req.Album)
		}
		if req.From != "" {
			args = append(args, "--from", req.From)
		}
		if req.To != "" {
			args = append(args, "--to", req.To)
		}
		if req.Favorites {
			args = append(args, "--favorites")
		}
		if req.Limit > 0 {
			args = append(args, "--limit", strconv.Itoa(req.Limit))
		}
		if req.ExcludeDays > 0 {
			args = append(args, "--exclude-days", strconv.Itoa(req.ExcludeDays))
		}
		if req.Version == "original" {
			args = append(args, "--version", "original")
		}
		if req.NoDedup {
			args = append(args, "--no-dedup")
		}
	case "import":
		if d == "" {
			return nil, fmt.Errorf("请填写导出目录")
		}
		args = []string{"import", d, "--json"}
		if req.Album != "" {
			args = append(args, "--album", req.Album)
		}
		if req.DryRun {
			args = append(args, "--dry-run")
		}
		if req.Limit > 0 {
			args = append(args, "--limit", strconv.Itoa(req.Limit))
		}
	case "verify":
		if d == "" {
			return nil, fmt.Errorf("请填写导出目录")
		}
		args = []string{"verify", d, "--json"}
	case "purge":
		if d == "" {
			return nil, fmt.Errorf("请填写导出目录")
		}
		args = []string{"purge", d, "--json"}
		if req.Confirm {
			args = append(args, "--confirm")
		}
		if req.Limit > 0 {
			args = append(args, "--limit", strconv.Itoa(req.Limit))
		}
		if req.IncludeShared {
			args = append(args, "--include-shared")
		}
	case "pending":
		if d == "" {
			return nil, fmt.Errorf("请填写导出目录")
		}
		args = []string{"pending", d, "--json"}
		if req.ExcludeDays > 0 {
			args = append(args, "--exclude-days", strconv.Itoa(req.ExcludeDays))
		}
	case "delete":
		if d == "" {
			return nil, fmt.Errorf("请填写导出目录")
		}
		args = []string{"delete", d, "--json"}
		if req.Confirm {
			args = append(args, "--confirm")
		}
	default:
		return nil, fmt.Errorf("未知命令: %s", req.Command)
	}
	return args, nil
}

type webServer struct {
	cli  string
	mu   sync.Mutex
	jobs map[string]*job
	seq  int
}

func resolveCLI(explicit string) string {
	candidates := []string{}
	if explicit != "" {
		candidates = append(candidates, explicit)
	}
	if env := os.Getenv("VIDEOVAULT_CLI"); env != "" {
		candidates = append(candidates, env)
	}
	if exe, err := os.Executable(); err == nil {
		dir := filepath.Dir(exe)
		candidates = append(candidates,
			filepath.Join(dir, "videovault"),
			filepath.Join(dir, "..", "rust", "target", "release", "videovault"),
			filepath.Join(dir, "..", "..", "rust", "target", "release", "videovault"),
		)
	}
	candidates = append(candidates, "rust/target/release/videovault", "videovault")
	for _, c := range candidates {
		if p, err := exec.LookPath(c); err == nil {
			return p
		}
	}
	return "videovault"
}

func (s *webServer) startJob(args []string) *job {
	j := &job{}
	cmd := exec.Command(s.cli, args...)
	cmd.Env = os.Environ()
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		j.done = true
		j.err = err.Error()
		return j
	}
	stderr, err := cmd.StderrPipe()
	if err != nil {
		j.done = true
		j.err = err.Error()
		return j
	}
	if err := cmd.Start(); err != nil {
		j.done = true
		j.err = err.Error()
		return j
	}
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		sc := bufio.NewScanner(stdout)
		sc.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
		for sc.Scan() {
			line := strings.TrimSpace(sc.Text())
			if line == "" {
				continue
			}
			j.mu.Lock()
			if json.Valid([]byte(line)) {
				j.events = append(j.events, json.RawMessage(line))
			} else {
				j.text = append(j.text, line)
			}
			j.mu.Unlock()
		}
	}()
	go func() {
		defer wg.Done()
		sc := bufio.NewScanner(stderr)
		sc.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
		for sc.Scan() {
			j.mu.Lock()
			j.text = append(j.text, sc.Text())
			j.mu.Unlock()
		}
	}()
	go func() {
		wg.Wait()
		err := cmd.Wait()
		code := 0
		if err != nil {
			if ee, ok := err.(*exec.ExitError); ok {
				code = ee.ExitCode()
			} else {
				code = -1
			}
		}
		j.mu.Lock()
		j.exitCode = code
		j.done = true
		j.mu.Unlock()
	}()
	return j
}

func (s *webServer) handleJobs(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]any{"error": "POST only"})
		return
	}
	var req jobRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "请求格式错误"})
		return
	}
	args, err := buildArgs(req)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": err.Error()})
		return
	}
	j := s.startJob(args)
	s.mu.Lock()
	s.seq++
	id := fmt.Sprintf("j%d", s.seq)
	s.jobs[id] = j
	s.mu.Unlock()
	writeJSON(w, http.StatusOK, map[string]any{"id": id, "args": args})
}

func (s *webServer) handleJob(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimPrefix(r.URL.Path, "/api/jobs/")
	s.mu.Lock()
	j := s.jobs[id]
	s.mu.Unlock()
	if j == nil {
		writeJSON(w, http.StatusNotFound, map[string]any{"error": "job not found"})
		return
	}
	j.mu.Lock()
	resp := map[string]any{
		"events":   j.events,
		"text":     j.text,
		"done":     j.done,
		"exitCode": j.exitCode,
		"error":    j.err,
	}
	if j.events == nil {
		resp["events"] = []json.RawMessage{}
	}
	if j.text == nil {
		resp["text"] = []string{}
	}
	j.mu.Unlock()
	writeJSON(w, http.StatusOK, resp)
}

func (s *webServer) handleLs(w http.ResponseWriter, r *http.Request) {
	p := r.URL.Query().Get("path")
	home, _ := os.UserHomeDir()
	if p == "" {
		p = home
	}
	if strings.HasPrefix(p, "~") {
		p = filepath.Join(home, strings.TrimPrefix(p, "~"))
	}
	if abs, err := filepath.Abs(p); err == nil {
		p = abs
	}
	info, err := os.Stat(p)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"exists": false, "path": p, "parent": filepath.Dir(p), "dirs": []string{}})
		return
	}
	if !info.IsDir() {
		p = filepath.Dir(p)
	}
	entries, _ := os.ReadDir(p)
	dirs := []string{}
	for _, e := range entries {
		name := e.Name()
		if strings.HasPrefix(name, ".") {
			continue
		}
		if e.IsDir() {
			dirs = append(dirs, name)
		}
	}
	sort.Strings(dirs)
	parent := filepath.Dir(p)
	if parent == p {
		parent = ""
	}
	writeJSON(w, http.StatusOK, map[string]any{"exists": true, "path": p, "parent": parent, "dirs": dirs})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func (s *webServer) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/api/jobs", s.handleJobs)
	mux.HandleFunc("/api/jobs/", s.handleJob)
	mux.HandleFunc("/api/ls", s.handleLs)
	mux.HandleFunc("/api/health", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "cli": s.cli})
	})
	dist, err := fs.Sub(webFS, "web/dist")
	if err != nil {
		panic(err)
	}
	files := http.FileServer(http.FS(dist))
	mux.Handle("/", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/" {
			w.Header().Set("Cache-Control", "no-store")
		}
		files.ServeHTTP(w, r)
	}))
	return mux
}

func serve(args []string) {
	fsFlag := flag.NewFlagSet("serve", flag.ExitOnError)
	addr := fsFlag.String("addr", "127.0.0.1:8788", "listen address")
	cli := fsFlag.String("cli", "", "path to the videovault CLI")
	openBrowser := fsFlag.Bool("open", false, "open the GUI in the default browser")
	_ = fsFlag.Parse(args)
	ws := &webServer{cli: resolveCLI(*cli), jobs: map[string]*job{}}
	ln, err := net.Listen("tcp", *addr)
	if err != nil {
		fmt.Fprintln(os.Stderr, "listen error:", err)
		os.Exit(1)
	}
	url := fmt.Sprintf("http://%s/", ln.Addr().String())
	fmt.Printf("VideoVault GUI: %s (cli: %s)\n", url, ws.cli)
	if *openBrowser {
		go func() {
			time.Sleep(150 * time.Millisecond)
			_ = exec.Command("open", url).Run()
		}()
	}
	srv := &http.Server{Handler: ws.routes(), ReadHeaderTimeout: 5 * time.Second}
	if err := srv.Serve(ln); err != nil {
		fmt.Fprintln(os.Stderr, "server error:", err)
		os.Exit(1)
	}
}

func main() {
	args := os.Args[1:]
	if len(args) == 0 {
		usage()
		os.Exit(2)
	}
	if args[0] == "serve" {
		serve(args[1:])
		return
	}
	if !bridgeMain(args) {
		usage()
		os.Exit(2)
	}
}
