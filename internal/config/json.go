package config

import "time"

// JSONConfig is what "keepalive config show --json" prints.
type JSONConfig struct {
	Path     string                 `json:"path"`
	Found    bool                   `json:"found"`
	Profile  string                 `json:"profile"` // "" when none is in use
	Profiles []string               `json:"profiles"`
	Settings map[string]JSONSetting `json:"settings"`
}

// JSONSetting is one effective setting. Durations are strings such as
// "2h30m0s"; a setting without a value is null.
type JSONSetting struct {
	Value  any    `json:"value"`
	Source Source `json:"source"`
}

// JSON is the effective configuration for programs.
func (r Resolved) JSON() JSONConfig {
	c := JSONConfig{Path: r.Path, Found: r.FileFound, Profile: r.Profile, Profiles: r.Profiles, Settings: map[string]JSONSetting{}}
	if c.Profiles == nil {
		c.Profiles = []string{}
	}
	for _, k := range Keys {
		s := JSONSetting{Source: r.Sources[k]}
		if _, set := r.value(k); set && (k != "notify" || s.Source != SourceDefault) {
			s.Value = r.jsonValue(k)
		}
		c.Settings[k] = s
	}
	return c
}

func (r Resolved) jsonValue(k string) any {
	switch k {
	case "battery":
		return r.Battery
	case "active":
		return r.Active
	case "active_keys":
		return r.ActiveKeys
	case "keep_display":
		return r.KeepDisplay
	case "notify":
		return r.Notify
	case "log":
		return r.Log
	case "schedule":
		return r.Schedule
	case "log_file":
		return r.LogFile
	}
	return map[string]time.Duration{
		"duration": r.Duration, "active_idle": r.ActiveIdle, "active_interval": r.ActiveInterval,
	}[k].String()
}
