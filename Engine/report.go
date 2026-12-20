package main

import (
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

type Thread struct {
	ID      string `json:"id"`
	Root    string `json:"root"`
	Title   string `json:"title"`
	Project string `json:"project"`
	Manual  bool   `json:"manual"`
}
type Group struct {
	Day   string `json:"day"`
	ID    string `json:"id"`
	Model string `json:"model"`
}
type Daily struct {
	Group
	Totals
}
type Report struct {
	Type       string   `json:"type"`
	Today      string   `json:"today"`
	Net        bool     `json:"net"`
	Partial    bool     `json:"partial"`
	Processed  int      `json:"processed"`
	Files      int      `json:"files"`
	Issues     int      `json:"issues"`
	Threads    []Thread `json:"threads"`
	Rows       []Daily  `json:"rows"`
	Projects   []string `json:"projects"`
	TodayTotal Totals   `json:"-"`
	Month      Totals   `json:"-"`
}
type Catalog struct {
	Titles, Parents, Ownership, Projects map[string]string
	Paths                                map[string][]string
}

func newCatalog() *Catalog {
	return &Catalog{map[string]string{}, map[string]string{}, map[string]string{}, map[string]string{}, map[string][]string{}}
}
func canonical(s string) string {
	if s == "" {
		return ""
	}
	if runtime.GOOS == "windows" {
		s = strings.ToLower(s)
	}
	return filepath.Clean(s)
}

// Only an unambiguous mapping may override Unclassified. A short folder
// name alone is not an identity, especially for generic worktree names.
func (c *Catalog) project(id string, j *Journal) string {
	if key, explicit := c.Ownership[id]; explicit {
		return c.Projects[key]
	}
	if j == nil {
		return ""
	}
	if name := c.Projects[j.ProjectID]; name != "" {
		return name
	}
	dir := canonical(j.Directory)
	known := map[string]bool{}
	for path := dir; path != "" && path != "."; path = filepath.Dir(path) {
		for _, key := range c.Paths[path] {
			known[key] = true
		}
		if len(known) != 0 || path == filepath.Dir(path) {
			break
		}
	}
	if len(known) != 1 {
		// Several projects can use one common base directory. Workspaces with
		// a second, unique root can disambiguate that parent.
		alt := map[string]bool{}
		for _, root := range j.Roots {
			keys := c.Paths[canonical(root)]
			if len(keys) == 1 && (len(known) == 0 || known[keys[0]]) {
				alt[keys[0]] = true
			}
		}
		if len(alt) == 1 {
			known = alt
		}
	}
	if len(known) == 1 {
		for k := range known {
			return c.Projects[k]
		}
	}
	if len(c.Paths) == 0 && filepath.IsAbs(dir) && dir != filepath.Dir(dir) {
		return clean(filepath.Base(dir), 100)
	}
	return ""
}

func report(logs []*Journal, c *Catalog, overrides map[string]string, now time.Time) Report {
	r := Report{Type: "data", Today: now.Format(time.DateOnly), Threads: []Thread{}, Rows: []Daily{}, Projects: []string{}}
	byID := map[string]*Journal{}
	segments := map[string][]*Journal{}
	for _, j := range logs {
		if j == nil {
			continue
		}
		segments[j.ID] = append(segments[j.ID], j)
		old := byID[j.ID]
		if old == nil || j.LastAt > old.LastAt || (j.LastAt == old.LastAt && len(j.Events) > len(old.Events)) {
			byID[j.ID] = j
		}
	}
	ids := make([]string, 0, len(byID))
	for id := range byID {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	projectSet := map[string]bool{}
	for _, name := range c.Projects {
		projectSet[name] = true
	}
	for _, name := range overrides {
		projectSet[name] = true
	}
	listed := map[string]bool{}
	depths := map[string]int{}
	for _, id := range ids {
		p := id
		visited := map[string]bool{}
		for {
			if visited[p] || len(visited) > 128 {
				p = id
				r.Issues++
				break
			}
			visited[p] = true
			parent := c.Parents[p]
			if j := byID[p]; parent == "" && j != nil {
				parent = j.Parent
			}
			if parent == "" {
				break
			}
			p = parent
		}
		depths[id] = len(visited)
		project, manual := overrides[p]
		if !manual {
			project = c.project(p, byID[p])
		}
		if project != "" {
			projectSet[project] = true
		}
		for _, key := range []string{p, id} {
			if listed[key] {
				continue
			}
			title := c.Titles[key]
			if j := byID[key]; title == "" && j != nil {
				title = j.Name
			}
			if title == "" {
				title = "#" + clean(key, 8)
			}
			r.Threads = append(r.Threads, Thread{key, p, title, project, manual})
			listed[key] = true
		}
	}
	// A replayed turn's receipt belongs to the original, not to descendants.
	sort.SliceStable(ids, func(a, b int) bool { return depths[ids[a]] < depths[ids[b]] })
	seen := map[string]bool{}
	groups := map[Group]Counts{}
	for _, id := range ids {
		parts := segments[id]
		sort.SliceStable(parts, func(a, b int) bool {
			if parts[a].LastAt != parts[b].LastAt {
				return parts[a].LastAt < parts[b].LastAt
			}
			return len(parts[a].Events) > len(parts[b].Events)
		})
		checkpoints := map[Counts]bool{}
		partial := false
		for _, j := range parts {
			if j.Partial {
				partial = true
			}
			events := j.Events
			if start := j.Carry; start != nil && !seen[start.Last.Receipt] && !checkpoints[start.Through] {
				base := start.Through
				base.Total -= start.Last.Total
				base.Input -= start.Last.Input
				base.Cached -= start.Last.Cached
				base.Output -= start.Last.Output
				if checkpoints[base] {
					events = append([]Event{start.Last}, events...)
				} else {
					partial = true
				}
			}
			if j.Previous != nil {
				checkpoints[*j.Previous] = true
			}
			for _, e := range events {
				if e.Receipt != "" {
					if seen[e.Receipt] {
						continue
					}
					seen[e.Receipt] = true
				}
				day := time.UnixMilli(e.At).In(now.Location()).Format(time.DateOnly)
				k := Group{day, id, e.Model}
				v := groups[k]
				v.add(e.Counts)
				groups[k] = v
			}
		}
		if partial {
			r.Issues++
		}
	}
	for key, counts := range groups {
		r.Rows = append(r.Rows, Daily{key, usageCost(key.Model, counts)})
	}
	sort.Slice(r.Rows, func(i, j int) bool {
		a, b := r.Rows[i], r.Rows[j]
		if a.Day != b.Day {
			return a.Day > b.Day
		}
		if a.ID != b.ID {
			return a.ID < b.ID
		}
		return a.Model < b.Model
	})
	for _, row := range r.Rows {
		if row.Day == r.Today {
			r.TodayTotal.add(row.Totals)
		}
		if row.Day[:7] == r.Today[:7] {
			r.Month.add(row.Totals)
		}
	}
	for name := range projectSet {
		if name != "" {
			r.Projects = append(r.Projects, name)
		}
	}
	sort.Strings(r.Projects)
	return r
}
