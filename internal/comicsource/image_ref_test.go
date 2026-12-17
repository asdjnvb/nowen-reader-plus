package comicsource

import "testing"

func TestImageDecodesManifestRefs(t *testing.T) {
	jmURL := "https://cdn-msp.jmapiproxy1.cc/media/photos/123456/00001.webp"
	jmResolved, err := resolveJMImageTarget(encodeJMPageRef(jmURL))
	if err != nil || jmResolved != jmURL {
		t.Fatalf("resolveJMImageTarget(ref) = %q, %v; want %q", jmResolved, err, jmURL)
	}
	if plain, err := resolveJMImageTarget(jmURL); err != nil || plain != jmURL {
		t.Fatalf("resolveJMImageTarget(raw) = %q, %v; want %q", plain, err, jmURL)
	}
	if _, err := resolveJMImageTarget("jm:%%%"); err == nil {
		t.Fatal("resolveJMImageTarget(invalid ref) should fail")
	}

	bikaURL := "https://storage1.go2778.com/static/abc.jpg"
	bikaResolved, err := resolveBikaImageTarget(encodeBikaPageRef(bikaURL))
	if err != nil || bikaResolved != bikaURL {
		t.Fatalf("resolveBikaImageTarget(ref) = %q, %v; want %q", bikaResolved, err, bikaURL)
	}
	if plain, err := resolveBikaImageTarget(bikaURL); err != nil || plain != bikaURL {
		t.Fatalf("resolveBikaImageTarget(raw) = %q, %v; want %q", plain, err, bikaURL)
	}
	if _, err := resolveBikaImageTarget("bika:%%%"); err == nil {
		t.Fatal("resolveBikaImageTarget(invalid ref) should fail")
	}
}

func TestImageRefDecodedTargetPassesHostValidation(t *testing.T) {
	jmURL := "https://cdn-msp.jmapiproxy1.cc/media/photos/123456/00001.webp"
	resolved, err := resolveJMImageTarget(encodeJMPageRef(jmURL))
	if err != nil {
		t.Fatalf("resolve JM ref: %v", err)
	}
	p := &jmProvider{}
	if !p.ValidateImageHost(resolved) {
		t.Fatalf("decoded JM target %q rejected by host validation", resolved)
	}

	bikaURL := "https://storage1.go2778.com/static/abc.jpg"
	resolvedBika, err := resolveBikaImageTarget(encodeBikaPageRef(bikaURL))
	if err != nil {
		t.Fatalf("resolve Bika ref: %v", err)
	}
	bp := &bikaProvider{imageHosts: map[string]bool{}}
	if !bp.ValidateImageHost(resolvedBika) {
		t.Fatalf("decoded Bika target %q rejected by host validation", resolvedBika)
	}
}
