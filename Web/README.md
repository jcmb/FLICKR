# FLICKR Web Viewer (Phase 2)

Deferred from v1. When implemented, this viewer should mirror native rules:

- Flickr API key/secret + user OAuth
- Privacy ceiling (default 4); never download ineligible images
- ~1080-equivalent sizes only (`url_h` → `url_k` → `url_b` → `url_c`)
- At most one Flickr REST list/metadata call per minute
- Dwell ≥ 15s (test mode: cache-only, shorter dwell allowed)
- Photostream or album source; order options
- On-device cache via Cache API / IndexedDB

No implementation in v1.
