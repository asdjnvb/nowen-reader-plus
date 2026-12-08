package store

import (
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/model"
)

func TestLibraryLockRoundTrip(t *testing.T) {
	setupTestDB(t)
	if err := RunMigrations(); err != nil {
		t.Fatalf("RunMigrations: %v", err)
	}

	lib := &model.Library{
		Name:     "Calibre Comics",
		Type:     "comic",
		Layout:   "calibre",
		Locked:   true,
		RootPath: "/calibre",
		Enabled:  true,
	}
	if err := CreateLibrary(lib); err != nil {
		t.Fatalf("CreateLibrary: %v", err)
	}

	fetched, err := GetLibraryByID(lib.ID)
	if err != nil || fetched == nil {
		t.Fatalf("GetLibraryByID: %v", err)
	}
	if fetched.Layout != "calibre" || !fetched.Locked {
		t.Fatalf("布局/锁定状态未持久化: %+v", fetched)
	}
	if !IsLibraryLocked(lib.ID) {
		t.Fatal("锁定状态未生效")
	}

	fetched.Locked = false
	if err := UpdateLibrary(fetched); err != nil {
		t.Fatalf("UpdateLibrary: %v", err)
	}
	if IsLibraryLocked(lib.ID) {
		t.Fatal("解锁后仍被判定为锁定")
	}
	if !IsValidLibraryLayout("calibre") || !IsValidLibraryLayout("standard") ||
		IsValidLibraryLayout("auto") || IsValidLibraryLayout("bogus") {
		t.Fatal("布局值校验错误")
	}
	if NormalizeLibraryLayout("") != "standard" || NormalizeLibraryLayout("auto") != "standard" ||
		NormalizeLibraryLayout("CALIBRE") != "calibre" {
		t.Fatal("布局值规范化错误")
	}
}
