package source

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestCookieChallengeRetry(t *testing.T) {
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		if r.Header.Get("Cookie") == "" {
			// First request: refuse and hand down a session cookie.
			http.SetCookie(w, &http.Cookie{Name: "challenge", Value: "sid123", Path: "/"})
			w.WriteHeader(http.StatusForbidden)
			_, _ = w.Write([]byte("blocked"))
			return
		}
		// Retry with the cookie: normal response, and confirm it was ours.
		if got := cookieHeaderValue(r, "challenge"); got != "sid123" {
			t.Errorf("retry cookie = %q, want sid123", got)
		}
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("ok"))
	}))
	defer server.Close()

	// Use a unique source id so the test cannot collide with a real jar.
	sourceID := "test-challenge-source"
	clearSourceCookies(sourceID)
	defer clearSourceCookies(sourceID)

	ctx := WithCookieContext(context.Background(), sourceID, true)
	result, err := FetchDetailed(ctx, server.URL, "", DefaultMaxPageBytes, nil, RequestOptions{})
	if err != nil {
		t.Fatalf("FetchDetailed error: %v", err)
	}
	if string(result.Body) != "ok" {
		t.Fatalf("body = %q, want ok", result.Body)
	}
	if requests != 2 {
		t.Fatalf("requests = %d, want 2 (403 then retry)", requests)
	}

	// Cookie must be persisted for the next request.
	if header := cookieHeaderFor(sourceID, hostOf(server.URL)); header == "" {
		t.Fatal("cookie was not persisted")
	}

	// A second call should already carry the cookie and skip the 403.
	requests = 0
	result, err = FetchDetailed(ctx, server.URL, "", DefaultMaxPageBytes, nil, RequestOptions{})
	if err != nil {
		t.Fatalf("second FetchDetailed error: %v", err)
	}
	if string(result.Body) != "ok" || requests != 1 {
		t.Fatalf("second call: body=%q requests=%d, want ok/1", result.Body, requests)
	}
}

func TestCookieChallengeNotPersistedWhenDisabled(t *testing.T) {
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		http.SetCookie(w, &http.Cookie{Name: "challenge", Value: "sid", Path: "/"})
		w.WriteHeader(http.StatusForbidden)
	}))
	defer server.Close()

	sourceID := "test-challenge-disabled"
	clearSourceCookies(sourceID)
	defer clearSourceCookies(sourceID)

	// cookieStore disabled: the challenge is still retried in memory (so the
	// source can recover), but the cookie must NOT be persisted to the jar.
	ctx := WithCookieContext(context.Background(), sourceID, false)
	_, err := FetchDetailed(ctx, server.URL, "", DefaultMaxPageBytes, nil, RequestOptions{})
	if err == nil || err.Error() != "HTTP 403" {
		t.Fatalf("err = %v, want HTTP 403", err)
	}
	if requests != 2 {
		t.Fatalf("requests = %d, want 2 (memory retry even when disabled)", requests)
	}
	if header := cookieHeaderFor(sourceID, hostOf(server.URL)); header != "" {
		t.Fatalf("cookie was persisted despite cookieStore disabled: %q", header)
	}
}

// cookieHeaderValue reads one cookie pair from a Cookie header.
func cookieHeaderValue(r *http.Request, name string) string {
	for _, cookie := range r.Cookies() {
		if cookie.Name == name {
			return cookie.Value
		}
	}
	return fmt.Sprintf("<missing %s>", name)
}
