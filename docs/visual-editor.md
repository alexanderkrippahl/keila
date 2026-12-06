# Visual campaign editor

New campaigns can choose **Visueller Baukasten**. This stores `type: mjml` and
`visual_editor: true` in campaign settings. Existing campaigns default to
`visual_editor: false` and retain their original editor. No migration is needed.

Both content and layout modes edit the same GrapesJS document. The database
stores an envelope `{format: "keila-visual-v1", project: ...}` in `json_body`
and the MJML export in `mjml_body`. Cloning preserves both. Interaction locks
are omitted from persisted project data. The 32 KiB campaign `data` field is
not used for editor state.

The LiveView hook acknowledges the two representations in one event before
saving, previewing, sending or scheduling. It flushes any active rich text
session first. Native form submissions are replayed in a new browser task,
including when the server already acknowledged the current document. Otherwise
the browser's reentrant-submit protection can silently ignore Save.

Preview uses Keila's existing Liquid/MRML renderer. Mail delivery, attachments,
recipient filtering and communication suppression use their existing paths.
Images use the existing project file manager. Normal/order salutations and the
unsubscribe link can be inserted at the cursor from the text toolbar.

The integration pins GrapesJS 0.23.9 / GrapesJS-MJML 1.0.8. The adapter retains
explicit MJML attributes on export to avoid plugin defaults overriding inherited
font sizes. Image changes update the underlying image `src` property and MJML
style/attribute state. Canvas table cells use content-box to match MJML hero
heights. These details must be rechecked when upgrading the packages.

## Verification

`mix test test/keila_web/live/visual_editor_test.exs` checks persistence, cloning,
legacy editor isolation, campaign creation, preview and an actual browser export
through the production Liquid/MRML pipeline.

With Mix and npm dependencies installed, run the browser harness from the repo:

```
npx --yes --package=vite@8.4.1 vite --config assets/test/visual-editor.vite.mjs
```

Open http://127.0.0.1:8768/visual-editor.html. It imports the actual editor but
replaces the server with an asynchronous acknowledgement; it cannot send mail.
Check Shift+Enter, immediate Save, repeated Save, reopen, adding two columns,
image replacement, placeholder insertion and switching modes. The result area
contains the saved and acknowledged documents for comparison. The production
image build also compiles the real assets and templates.

### Button and link editing regression

The original content mode hid the entire inspector, including the button's only
href trait. A dedicated content panel now remains visible in both modes. Button
text/URL, normal link text/URL and image alt/URL changes update the actual models.
It finishes active canvas editing before changing the model, and Save waits for
these pending changes before serializing and requesting server acknowledgement.
An invalid destination blocks Save instead of silently publishing an older URL.

Run `checkButtonEditing(tab)` from `assets/test/visual-editor-buttons.cua.js` in
the CUA browser runtime against the harness. It edits a button in content mode
while the canvas rich-text editor is active, saves immediately, checks both
representations and the acknowledgement, then reopens and checks the fields.
The old version fails because Button-Text/Zieladresse controls are unavailable.
Download the harness fixture using its test-fixture link. The captured fixture
in `test/fixtures/visual-editor-buttons.json` also goes through the real LiveView
save and Liquid/MRML renderer in `visual_editor_test.exs`, checking the final HTML
button text and destination, including ampersands in both.

Also verified in the browser: undo/redo of URLs, mailto links, automatic https for
bare domains, rejection of javascript URLs, normal text-link editing and the
native image dialog. Production data and existing campaign bodies are unchanged.

Prototype evidence: branch `prototype/visual-newsletter-editor`, commit
`c36a2ca`. Only validated decisions were transferred into the integration.
