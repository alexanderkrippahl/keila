# Block editor roundtrip regression

This browser test uses the real Keila `BlockEditor`, including Editor.js saving,
its tool sanitizers, the DOMPurify input boundary, and the focus-out handler.
It requires the project's existing JavaScript dependencies and esbuild.

Build into a temporary directory, copy `block-editor-roundtrip.html` there as
`index.html`, and serve that directory on localhost:

```sh
mkdir -p /tmp/keila-editor-test
_build/esbuild-linux-x64 assets/test/block-editor-roundtrip.js --bundle --outfile=/tmp/keila-editor-test/editor-test.js
cp assets/test/block-editor-roundtrip.html /tmp/keila-editor-test/index.html
python3 -m http.server 8766 --bind 127.0.0.1 --directory /tmp/keila-editor-test
```

Open `http://127.0.0.1:8766/` in a browser. The page must show `PASS` for loading,
saving, and reloading heading and paragraph line breaks. It also checks that
bold text and heading level survive while an event attribute on `<br>` is removed.

For a keyboard check, replace the first heading with `Gästeabend`, press
Shift+Enter and type `Das Gute`. Click **Reload edited heading**. The resulting
heading must still span two lines and the status must show
`PASS: edited heading survived reload: Gästeabend<br>Das Gute`.

Before the fix, the unchanged first save produced `GästeabendLorem Ipsum`.
The upstream Heading tool saved `innerHTML`, but its empty text sanitizer removed
`<br>`. Keila's subclass retains a bare `<br>` without allowing arbitrary tags or
attributes. Both top-level and layout headings use this subclass.
