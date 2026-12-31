# Scour site

Static marketing site for [Scour](https://github.com/WillCraig/scour). Everything needed to preview it lives in this folder.

## Run locally

From the repository root:

```sh
python3 -m http.server 8765 --directory site
```

Then open [http://127.0.0.1:8765](http://127.0.0.1:8765).

No package install is required. The pages are plain HTML, CSS, and a little vanilla JavaScript.

## Design file

The editable Bleed design is [`design/scour-site.bleed`](design/scour-site.bleed). It includes desktop, phone, and Open Graph frames. Keep it local; do not publish a shared Bleed link unless you mean to.

PNG previews of the implemented site live in [`design/previews/`](design/previews/).

## Fonts

Self-hosted under the SIL Open Font License. License texts live next to the files:

- Fraunces — [`fonts/OFL-Fraunces.txt`](fonts/OFL-Fraunces.txt)
- Newsreader — [`fonts/OFL-Newsreader.txt`](fonts/OFL-Newsreader.txt)
- IBM Plex Mono — [`fonts/OFL-IBMPlexMono.txt`](fonts/OFL-IBMPlexMono.txt)

## Notes

The copy describes the one-word Scour flow. Existing v0.1.0 release binaries may predate that flow. Do not deploy from this folder until Will asks; the repository is private.
