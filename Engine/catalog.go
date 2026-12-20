package main

import (
	"bufio"
	"database/sql"
	"encoding/json"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
)

// Host data is read-only and optional. Unknown schemas still allow journal
// accounting, session names from the index and manual classification.
func loadCatalog(home string) *Catalog {
	c := newCatalog()
	entries, _ := os.ReadDir(home)
	var state string
	best := -1
	for _, f := range entries {
		if !f.Type().IsRegular() || !strings.HasPrefix(f.Name(), "state_") || !strings.HasSuffix(f.Name(), ".sqlite") {
			continue
		}
		n, err := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(f.Name(), "state_"), ".sqlite"))
		if err == nil && n > best {
			state = filepath.Join(home, f.Name())
			best = n
		}
	}
	if state != "" {
		c.readState(state)
	}
	c.readDesktop(filepath.Join(home, ".codex-global-state.json"))
	p := filepath.Join(home, "session_index.jsonl")
	if fi, err := os.Lstat(p); err == nil && fi.Mode().IsRegular() {
		if f, err := os.Open(p); err == nil {
			defer f.Close()
			s := bufio.NewScanner(f)
			s.Buffer(make([]byte, 65536), 1024*1024)
			for s.Scan() {
				var x struct {
					ID    string
					Title string `json:"thread_name"`
				}
				if json.Unmarshal(s.Bytes(), &x) == nil && x.Title != "" && x.ID != "" {
					c.Titles[strings.ToLower(x.ID)] = clean(x.Title, 180)
				}
			}
		}
	}
	return c
}
func sqlitePath(p string) string {
	path := filepath.ToSlash(p)
	if runtime.GOOS == "windows" && !strings.HasPrefix(path, "/") {
		path = "/" + path
	}
	return (&url.URL{Scheme: "file", Path: path}).String()
}
func (c *Catalog) readState(state string) {
	db, err := sql.Open("sqlite", sqlitePath(state)+"?mode=ro&_pragma=query_only(1)&_pragma=trusted_schema(0)&_pragma=busy_timeout(250)")
	if err != nil {
		return
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	pairs := func(q string, fn func(string, string)) {
		r, err := db.Query(q)
		if err != nil {
			return
		}
		defer r.Close()
		for r.Next() {
			var a, b string
			if r.Scan(&a, &b) == nil && a != "" && b != "" {
				fn(a, b)
			}
		}
	}
	pairs("SELECT id,name FROM projects", func(id, name string) { c.Projects[id] = clean(name, 100) })
	pairs("SELECT project_id,path FROM project_roots", func(id, path string) {
		p := canonical(path)
		if c.Projects[id] != "" && filepath.IsAbs(p) {
			c.Paths[p] = append(c.Paths[p], id)
		}
	})
	pairs("SELECT id,project_id FROM threads WHERE project_id IS NOT NULL", func(id, p string) { c.Ownership[strings.ToLower(id)] = p })
	pairs("SELECT id,name FROM threads WHERE name IS NOT NULL", func(id, n string) { c.Titles[strings.ToLower(id)] = clean(n, 180) })
	pairs("SELECT child_thread_id,parent_thread_id FROM thread_spawn_edges", func(id, p string) { c.Parents[strings.ToLower(id)] = strings.ToLower(p) })
}

// Desktop installations can keep explicit sidebar assignments outside state_*.sqlite.
// Only decode local project metadata. Ignore remote hosts and unrelated preferences.
func (c *Catalog) readDesktop(path string) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 32<<20 {
		return
	}
	f, err := os.Open(path)
	if err != nil {
		return
	}
	defer f.Close()
	var state struct {
		Projects    map[string]struct{ ID, Name string }               `json:"local-projects"`
		Assignments map[string]struct{ ProjectKind, ProjectID string } `json:"thread-project-assignments"`
		Migrations  map[string]map[string]string                       `json:"app-server-project-id-by-legacy-project-id-by-host"`
		Unassigned  []string                                           `json:"projectless-thread-ids"`
	}
	if json.NewDecoder(io.LimitReader(f, 32<<20)).Decode(&state) != nil {
		return
	}
	aliases := map[string]string{}
	for id, p := range state.Projects {
		if id == "" || p.ID != id {
			continue
		}
		for host, m := range state.Migrations {
			if !strings.HasPrefix(host, "local") || c.Projects[m[id]] == "" {
				continue
			}
			if v := aliases[id]; v != "" && v != m[id] {
				delete(aliases, id)
				break
			}
			aliases[id] = m[id]
		}
		if aliases[id] == "" {
			aliases[id] = id
			if c.Projects[id] == "" {
				c.Projects[id] = clean(p.Name, 100)
			}
		}
	}
	for _, id := range state.Unassigned {
		key := strings.ToLower(id)
		if _, exists := c.Ownership[key]; !exists {
			c.Ownership[key] = ""
		}
	}
	for id, a := range state.Assignments {
		key := strings.ToLower(id)
		if _, exists := c.Ownership[key]; exists || a.ProjectKind != "local" {
			continue
		}
		p := a.ProjectID
		if alias := aliases[p]; alias != "" {
			p = alias
		}
		c.Ownership[key] = p
	}
}
