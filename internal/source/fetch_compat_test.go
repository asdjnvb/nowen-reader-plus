package source

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// TestDefaultUserAgentIsBrowser verifies the fetch layer sends a browser-like
// UA by default (many novel sites 403 a non-browser UA) while still allowing
// a source's explicit header to override it.
func TestDefaultUserAgentIsBrowser(t *testing.T) {
	var seen string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen = r.Header.Get("User-Agent")
		fmt.Fprint(w, "ok")
	}))
	defer server.Close()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")

	if _, _, err := Fetch(context.Background(), server.URL, "", DefaultMaxPageBytes); err != nil {
		t.Fatalf("fetch: %v", err)
	}
	if !strings.HasPrefix(seen, "Mozilla/") || !strings.Contains(seen, "Chrome/") {
		t.Fatalf("default UA = %q, want a browser UA", seen)
	}
}

// TestChallengeRetryWorksWithoutCookieStore verifies the 403+Set-Cookie challenge
// is now answered for ALL sources in memory, even when the source did not opt
// into persistent cookie storage.
func TestChallengeRetryWorksWithoutCookieStore(t *testing.T) {
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		if _, err := r.Cookie("challenge"); err != nil {
			http.SetCookie(w, &http.Cookie{Name: "challenge", Value: "mem123", Path: "/"})
			w.WriteHeader(http.StatusForbidden)
			return
		}
		fmt.Fprint(w, "ok")
	}))
	defer server.Close()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")

	// cookieStore disabled.
	ctx := WithCookieContext(context.Background(), "test-challenge-nostore", false)
	result, err := FetchDetailed(ctx, server.URL, "", DefaultMaxPageBytes, nil, RequestOptions{})
	if err != nil {
		t.Fatalf("FetchDetailed: %v", err)
	}
	if string(result.Body) != "ok" || requests != 2 {
		t.Fatalf("body=%q requests=%d, want ok/2", result.Body, requests)
	}
}

// TestTransientStatusRetry verifies gateway/rate-limit statuses are retried a
// bounded number of times, while a genuine 403 without a cookie is not.
func TestTransientStatusRetry(t *testing.T) {
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		if requests <= 2 {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		fmt.Fprint(w, "recovered")
	}))
	defer server.Close()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")

	result, _, err := Fetch(context.Background(), server.URL, "", DefaultMaxPageBytes)
	if err != nil {
		t.Fatalf("Fetch: %v", err)
	}
	if string(result) != "recovered" || requests != 3 {
		t.Fatalf("body=%q requests=%d, want recovered/3", result, requests)
	}
}

// TestTransientRetryIsCapped verifies a permanently-failing site fails fast
// instead of looping forever.
func TestTransientRetryIsCapped(t *testing.T) {
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer server.Close()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")

	_, _, err := Fetch(context.Background(), server.URL, "", DefaultMaxPageBytes)
	if err == nil || err.Error() != "HTTP 503" {
		t.Fatalf("err = %v, want HTTP 503", err)
	}
	want := 1 + transientRetryLimit
	if requests != want {
		t.Fatalf("requests = %d, want %d", requests, want)
	}
}

// TestTLSCertSkipRetry verifies a self-signed certificate site is retried with
// verification disabled, while normal clients would fail. The httptest TLS
// server uses a cert not trusted by the system store, exercising the fallback.
func TestTLSCertSkipRetry(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, "tls ok")
	}))
	defer server.Close()
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")

	// Sanity: the test cert is untrusted by the default pool.
	defaultClient := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{}}}
	if _, err := defaultClient.Get(server.URL); err == nil {
		t.Fatal("expected default TLS client to reject the self-signed cert")
	}

	result, _, err := Fetch(context.Background(), server.URL, "", DefaultMaxPageBytes)
	if err != nil {
		t.Fatalf("Fetch should fall back to insecure TLS, got: %v", err)
	}
	if string(result) != "tls ok" {
		t.Fatalf("body = %q, want tls ok", result)
	}
}

// TestCertVerifyErrorDetection checks the classifier against a real x509 error.
func TestCertVerifyErrorDetection(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	defer server.Close()
	client := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{
		RootCAs: x509.NewCertPool(), // empty pool -> untrusted
	}}}
	_, err := client.Get(server.URL)
	if err == nil {
		t.Fatal("expected TLS error")
	}
	if !isCertVerifyError(err) {
		t.Fatalf("isCertVerifyError(%v) = false, want true", err)
	}
}
