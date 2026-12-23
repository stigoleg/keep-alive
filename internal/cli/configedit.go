package cli

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"

	"github.com/spf13/cobra"

	"github.com/stigoleg/keep-alive/v2/internal/config"
)

func (a *App) configSetCommand() *cobra.Command {
	cmd := &cobra.Command{
		Use:   "set KEY=VALUE...",
		Short: "Change settings in the config file",
		Long: `Change settings in the config file, or in one of its profiles with --profile.
The file is created when there is none, and so is the profile. Comments and all
other settings stay as they are; nothing changes when a value is not valid.

Keys are the ones "keepalive config show" lists. In a profile, battery=0,
duration= and schedule= turn off what the file sets outside it.`,
		Example: `  keepalive config set battery=20
  keepalive config set --profile work active=true schedule="Mon-Fri 08:00-16:00"`,
		RunE: func(cmd *cobra.Command, args []string) error {
			var changes []config.Change
			for _, arg := range args {
				k, v, ok := strings.Cut(arg, "=")
				if !ok {
					return usageErr(fmt.Errorf("%q is not KEY=VALUE", arg), `e.g. "keepalive config set battery=20"`)
				}
				changes = append(changes, config.Change{Key: settingKey(k), Value: v})
			}
			return a.editConfig(cmd, changes)
		},
	}
	return a.editsProfile(cmd, "change the settings of this profile, which is added when it is new")
}

func (a *App) configUnsetCommand() *cobra.Command {
	cmd := &cobra.Command{
		Use:   "unset KEY...",
		Short: "Remove settings from the config file",
		Long: `Remove settings from the config file, so that their defaults apply, or from one
of its profiles with --profile, so that the settings outside it apply. Outside
the profiles the line stays as a comment.`,
		Example: `  keepalive config unset battery
  keepalive config unset --profile work schedule`,
		RunE: func(cmd *cobra.Command, args []string) error {
			var changes []config.Change
			for _, arg := range args {
				changes = append(changes, config.Change{Key: settingKey(arg), Unset: true})
			}
			return a.editConfig(cmd, changes)
		},
	}
	return a.editsProfile(cmd, "remove them from this profile")
}

func (a *App) configRemoveProfileCommand() *cobra.Command {
	return &cobra.Command{
		Use:               "remove-profile NAME",
		Short:             "Remove a profile from the config file",
		Long:              `Remove a profile and all its settings from the config file.`,
		Example:           `  keepalive config remove-profile work`,
		Args:              cobra.ExactArgs(1),
		ValidArgsFunction: a.completeProfile,
		RunE: func(cmd *cobra.Command, args []string) error {
			path, _, err := a.configPath(cmd)
			if err != nil {
				return runtimeErr(err, "")
			}
			if err := config.RemoveProfile(path, args[0]); err != nil {
				return usageErr(err, `see "keepalive config show"`)
			}
			fmt.Fprintf(a.Stdout, "removed the profile %s from %s\n", args[0], path)
			return nil
		},
	}
}

// settingKey accepts a flag's name for a key: active-idle for active_idle.
func settingKey(s string) string { return strings.ReplaceAll(strings.TrimSpace(s), "-", "_") }

func (a *App) editsProfile(cmd *cobra.Command, usage string) *cobra.Command {
	cmd.Flags().String(config.ProfileFlag, "", usage)
	_ = cmd.RegisterFlagCompletionFunc(config.ProfileFlag, a.completeProfile)
	cmd.Args = func(cmd *cobra.Command, args []string) error {
		if len(args) == 0 && !cmd.Flags().Changed(config.ProfileFlag) {
			return errors.New("name at least one setting")
		}
		return nil
	}
	cmd.ValidArgs = config.Keys
	return cmd
}

func (a *App) editConfig(cmd *cobra.Command, changes []config.Change) error {
	path, _, err := a.configPath(cmd)
	if err != nil {
		return runtimeErr(err, "pass --config to choose a file")
	}
	profile, _ := cmd.Flags().GetString(config.ProfileFlag)
	if err := config.Edit(path, strings.TrimSpace(profile), changes); err != nil {
		return usageErr(err, `see "keepalive config show" for the settings`)
	}
	fmt.Fprintf(a.Stdout, "updated %s\n", path)
	return nil
}

func writeJSON(w io.Writer, v any) error {
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return runtimeErr(err, "")
	}
	return nil
}
