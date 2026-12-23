//go:build !unix && !windows

package config

import "errors"

func tryLock(string) (unlock func(), err error) { return nil, errors.ErrUnsupported }
