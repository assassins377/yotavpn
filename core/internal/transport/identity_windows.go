//go:build windows

package transport

import (
	"errors"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const (
	serviceName = "YotaVPND"
	clientValue = "ClientSid"
	systemSID   = "S-1-5-18"
	paramKey    = `SYSTEM\CurrentControlSet\Services\YotaVPND\Parameters`
)

// ClientSID is the interactive user allowed to connect.
// A service reads the SID stored at install. A console run uses the current user.
func ClientSID(service bool) (string, error) {
	if service {
		key, err := registry.OpenKey(registry.LOCAL_MACHINE, paramKey, registry.QUERY_VALUE)
		if err != nil {
			return "", errors.New("Служба YotaVPN не знает пользователя. Установите её командой install.")
		}
		defer key.Close()
		sid, _, err := key.GetStringValue(clientValue)
		if err != nil || sid == "" {
			return "", errors.New("Служба YotaVPN не знает пользователя. Установите её командой install.")
		}
		return sid, nil
	}
	return currentUserSID()
}

func currentUserSID() (string, error) {
	token := windows.GetCurrentProcessToken()
	user, err := token.GetTokenUser()
	if err != nil {
		return "", err
	}
	return user.User.Sid.String(), nil
}

func storeClientSID(sid string) error {
	key, _, err := registry.CreateKey(registry.LOCAL_MACHINE, paramKey, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer key.Close()
	return key.SetStringValue(clientValue, sid)
}

func elevated() bool {
	var admin *windows.SID
	err := windows.AllocateAndInitializeSid(&windows.SECURITY_NT_AUTHORITY, 2,
		windows.SECURITY_BUILTIN_DOMAIN_RID, windows.DOMAIN_ALIAS_RID_ADMINS,
		0, 0, 0, 0, 0, 0, &admin)
	if err != nil {
		return false
	}
	defer windows.FreeSid(admin)
	member, err := windows.GetCurrentProcessToken().IsMember(admin)
	return err == nil && member
}

func allowSID(got, client string) bool {
	return got == client || got == systemSID
}
