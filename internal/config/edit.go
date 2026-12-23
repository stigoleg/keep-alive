package config

import (
	"bytes"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"github.com/pelletier/go-toml/v2"
)

// Change is one edit of the config file: Key gets Value, written as on the
// command line, or is removed.
type Change struct {
	Key, Value string
	Unset      bool
}

// errByHand means that the file is written in a way the line editor does not
// follow, such as a value over several lines or a profile as an inline table.
var errByHand = errors.New("the config file is written in a way this command cannot edit; change it in an editor")

// Edit changes the config file at path: the settings of profile, or those
// outside the profiles when it is "". A missing file starts as the Template
// and a missing profile is added. Comments and all other lines stay as they
// are, and nothing is written unless the result is a valid file that differs
// from the old one in just these changes.
func Edit(path, profile string, changes []Change) error {
	return editFile(path, func(f *lines, want map[string]any) error {
		table := want
		if profile != "" {
			table = subTable(subTable(want, profilesKey), profile)
		}
		for _, c := range changes {
			if _, ok := keyKinds[c.Key]; !ok {
				return fmt.Errorf("unknown key %q (valid keys: %s)", c.Key, strings.Join(Keys, ", "))
			}
			if c.Unset {
				delete(table, c.Key)
				f.unset(profile, c.Key)
				continue
			}
			literal, err := checkedLiteral(profile, c)
			if err != nil {
				return fmt.Errorf("%s: %w", c.Key, err)
			}
			line := c.Key + " = " + literal
			table[c.Key] = decode([]byte(line))[c.Key]
			f.set(profile, c.Key, line)
		}
		if len(changes) == 0 && profile != "" {
			f.addProfile(profile)
		}
		return nil
	})
}

// RemoveProfile deletes a profile and its settings from the file at path.
func RemoveProfile(path, name string) error {
	return editFile(path, func(f *lines, want map[string]any) error {
		profiles, _ := want[profilesKey].(map[string]any)
		if _, ok := profiles[name]; !ok {
			return fmt.Errorf("no profile %q in %s", name, path)
		}
		if delete(profiles, name); len(profiles) == 0 {
			delete(want, profilesKey)
		}
		f.removeProfile(name)
		return nil
	})
}

// editFile runs edit on the lines of the file at path, and on the decoded
// document it is to become, and writes the lines if they say the same.
func editFile(path string, edit func(f *lines, want map[string]any) error) error {
	if real, err := filepath.EvalSymlinks(path); err == nil {
		path = real // replace the file, not a link to it
	}
	mode := fs.FileMode(0o600)
	old, err := os.ReadFile(path)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		old = []byte(Template)
	case err != nil:
		return err
	default:
		if info, err := os.Stat(path); err == nil {
			mode = info.Mode().Perm()
		}
	}
	want := decode(old)
	if want == nil {
		var doc map[string]any
		return &Error{Source: "config file " + path, Err: toml.Unmarshal(old, &doc)}
	}
	f := &lines{list: strings.SplitAfter(string(old), "\n")}
	if err := edit(f, want); err != nil {
		return err
	}
	text := []byte(strings.Join(f.list, ""))
	if got := decode(text); got == nil || !reflect.DeepEqual(normal(got), normal(want)) {
		return errByHand
	}
	check := Resolved{Config: Defaults(), Sources: map[string]Source{}}
	if _, err := check.applyFile(text); err != nil {
		return &Error{Source: "config file " + path, Err: err}
	}
	if bytes.Equal(text, old) {
		return nil
	}
	return replaceFile(path, text, mode)
}

// replaceFile writes the file next to path and moves it there, so a crash or
// a full disk never leaves half a config file.
func replaceFile(path string, data []byte, mode fs.FileMode) (err error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".config-*.toml")
	if err != nil {
		return err
	}
	defer func() {
		if err != nil {
			tmp.Close()
			os.Remove(tmp.Name())
		}
	}()
	if _, err := tmp.Write(data); err != nil {
		return err
	}
	if err := tmp.Chmod(mode); err != nil && !errors.Is(err, errors.ErrUnsupported) {
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// checkedLiteral is the TOML value for c, once the key accepts it.
func checkedLiteral(profile string, c Change) (string, error) {
	scratch := Defaults()
	set := setKey
	if profile != "" {
		set = setProfileKey
	}
	raw := strings.TrimSpace(c.Value)
	if err := set(&scratch, c.Key, raw); err != nil {
		return "", err
	}
	switch keyKinds[c.Key] {
	case kindInt:
		if raw == "" {
			return "0", nil
		}
		n, err := strconv.Atoi(raw)
		return strconv.Itoa(n), err
	case kindBool:
		b, err := parseBool(raw)
		return strconv.FormatBool(b), err
	}
	return tomlString(raw)
}

func tomlString(s string) (string, error) {
	plain := !strings.ContainsFunc(s, func(r rune) bool { return r < ' ' || r == 0x7f || r == '"' || r == '\\' })
	if plain {
		return `"` + s + `"`, nil
	}
	b, err := toml.Marshal(map[string]string{"k": s})
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(strings.TrimPrefix(string(b), "k = ")), nil
}

// decode returns the document in data, or nil when it is not TOML.
func decode(data []byte) map[string]any {
	doc := map[string]any{}
	if toml.Unmarshal(data, &doc) != nil {
		return nil
	}
	return doc
}

// normal drops an empty table of profiles, which means the same as none.
func normal(doc map[string]any) map[string]any {
	if p, ok := doc[profilesKey].(map[string]any); ok && len(p) == 0 {
		delete(doc, profilesKey)
	}
	return doc
}

func subTable(doc map[string]any, key string) map[string]any {
	t, ok := doc[key].(map[string]any)
	if !ok {
		t = map[string]any{}
		doc[key] = t
	}
	return t
}

// lines is a config file, one entry per line with its line ending.
type lines struct{ list []string }

var bareKey = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)

// section is the range of lines that belong to profile ("" for the part
// before the first table), without the table's header; ok is false when the
// file has no such table.
func (f *lines) section(profile string) (from, to int, ok bool) {
	from, ok = 0, profile == ""
	for i, l := range f.list {
		if !strings.HasPrefix(strings.TrimSpace(l), "[") {
			continue
		}
		if ok {
			return from, i, true
		}
		if p, is := decode([]byte(l))[profilesKey].(map[string]any); is {
			if _, is := p[profile]; is {
				from, ok = i+1, true
			}
		}
	}
	return from, len(f.list), ok
}

// find is the line in [from, to) that sets key, or where a comment has the
// key as an example ("# battery = 20"); -1 when there is none.
func (f *lines) find(from, to int, key string) (at int, comment bool) {
	at = -1
	for i := from; i < to; i++ {
		l := strings.TrimSpace(f.list[i])
		text, isComment := strings.CutPrefix(l, "#")
		if name, _, ok := strings.Cut(text, "="); !ok || strings.Trim(name, " \t\"'") != key {
			continue
		}
		if !isComment {
			return i, false
		}
		if _, ok := decode([]byte(text))[key]; ok && at < 0 {
			at, comment = i, true
		}
	}
	return at, comment
}

// set writes line, "key = value", in the profile's section.
func (f *lines) set(profile, key, line string) {
	from, to, ok := f.section(profile)
	if !ok {
		f.addProfile(profile)
		from, to, _ = f.section(profile)
	}
	if at, comment := f.find(from, to, key); at >= 0 {
		if !comment {
			line += trailingComment(f.list[at])
		}
		f.list[at] = line + ending(f.list[at])
		return
	}
	// After the last line that says something, so that comments above the
	// next table stay with it.
	at := to
	for at > from && !f.says(at-1) {
		at--
	}
	if at == 0 && profile == "" { // nothing but comments: below them
		at = to
		for at > 0 && strings.TrimSpace(f.list[at-1]) == "" {
			at--
		}
	}
	f.insert(at, line)
}

// says reports whether line i is more than a comment or blank.
func (f *lines) says(i int) bool {
	l := strings.TrimSpace(f.list[i])
	return l != "" && l[0] != '#'
}

// unset takes key out: outside the profiles its line becomes a comment, as
// in the template.
func (f *lines) unset(profile, key string) {
	from, to, _ := f.section(profile)
	at, comment := f.find(from, to, key)
	switch {
	case at < 0 || comment:
	case profile == "":
		f.list[at] = "# " + strings.TrimLeft(f.list[at], " \t")
	default:
		f.list = slices.Delete(f.list, at, at+1)
	}
}

func (f *lines) addProfile(name string) {
	if _, _, ok := f.section(name); ok {
		return
	}
	if !bareKey.MatchString(name) {
		name, _ = tomlString(name)
	}
	end := len(f.list)
	for end > 0 && strings.TrimSpace(f.list[end-1]) == "" {
		end--
	}
	f.list = f.list[:end]
	if end > 0 {
		f.insert(end, "")
	}
	f.insert(len(f.list), "["+profilesKey+"."+name+"]")
}

func (f *lines) removeProfile(name string) {
	from, to, ok := f.section(name)
	if !ok {
		return
	}
	if to < len(f.list) { // comments right above the next table are its own
		for to > from && strings.HasPrefix(strings.TrimSpace(f.list[to-1]), "#") {
			to--
		}
	}
	f.list = slices.Delete(f.list, from-1, to)
}

func (f *lines) insert(at int, line string) {
	if at > 0 && !strings.HasSuffix(f.list[at-1], "\n") {
		if f.list[at-1] == "" {
			at--
			f.list = slices.Delete(f.list, at, at+1)
		} else {
			f.list[at-1] += "\n"
		}
	}
	f.list = slices.Insert(f.list, at, line+"\n")
}

func ending(l string) string { return l[len(strings.TrimRight(l, "\r\n")):] }

// trailingComment is the comment after a value, with the space before it.
func trailingComment(l string) string {
	l = strings.TrimRight(l, "\r\n")
	var quote rune
	escaped := false
	for i, r := range l {
		switch {
		case escaped:
			escaped = false
		case quote != 0:
			if r == '\\' && quote == '"' {
				escaped = true
			} else if r == quote {
				quote = 0
			}
		case r == '"' || r == '\'':
			quote = r
		case r == '#':
			return l[len(strings.TrimRight(l[:i], " \t")):]
		}
	}
	return ""
}
