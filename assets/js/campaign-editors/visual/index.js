import grapesjs from "grapesjs"
import mjmlModule from "grapesjs-mjml"
import de from "grapesjs/locale/de.js"
import ContentPanel from "./content-panel"
import GlobalBlocks, {GLOBAL_BLOCK} from "./global-blocks"

const mjmlPlugin = mjmlModule.default || mjmlModule
const FORMAT = "keila-visual-v1"
const tokens = {
  normal: '{{ contact.data.anrede_normal | default: "Guten Tag," | escape }}',
  orden: '{{ contact.data.anrede_orden | default: "Liebe Brüder," | escape }}'
}
const text = (content) => `<mj-text font-family="Georgia, serif" font-size="16px" line-height="28px" color="#102044">${content}</mj-text>`
const walk = (component, fn) => {
  fn(component)
  component.components().each(child => walk(child, fn))
}

// Store the editable project and its MJML export together. The server remains the
// authority for Liquid rendering, recipient suppression and mail delivery.
export default class VisualEditor {
  constructor(el, hook) {
    this.el = el
    this.hook = hook
    this.projectInput = el.querySelector("[data-visual-project]")
    this.mjmlInput = el.querySelector("[data-visual-mjml]")
    this.permissions = new WeakMap()
    this.mode = "content"
    this.loading = true
    this.ready = false
    this.queue = Promise.resolve()
    this.abort = new AbortController()
    this.message("Editor wird geladen …")
    this.guardActions()
    this.globals = new GlobalBlocks(this)
    try { this.init() } catch (error) { this.fail(error) }
  }

  init() {
    const stored = JSON.parse(this.projectInput.value || "{}")
    if (Object.keys(stored).length && stored.format !== FORMAT) {
      throw new Error("Dieses Dokument verwendet ein anderes Editorformat.")
    }
    this.editor = grapesjs.init({
      container: this.el.querySelector("[data-canvas]"), height: "100%",
      storageManager: false, telemetry: false, noticeOnUnload: false,
      allowScripts: false, panels: {defaults: []},
      parser: {optionsHtml: {allowScripts: false, allowUnsafeAttr: false}},
      i18n: {locale: "de", detectLocale: false, messages: {de}},
      blockManager: {appendTo: this.el.querySelector("[data-blocks]")},
      styleManager: {appendTo: this.el.querySelector("[data-styles]")},
      traitManager: {appendTo: this.el.querySelector("[data-traits]")},
      layerManager: {appendTo: this.el.querySelector("[data-layers]")},
      selectorManager: {componentFirst: true},
      assetManager: {upload: false, custom: {open: () => this.chooseImage()}},
      deviceManager: {devices: [
        {id: "desktop", name: "Desktop", width: ""},
        {id: "mobile", name: "Mobil", width: "390px", widthMedia: "480px"}
      ]},
      canvasCss: 'td{box-sizing:content-box} [data-gjs-type="mj-body"] > div {padding:0!important} [data-gjs-type="keila-global-block"] * {pointer-events:none!important}',
      plugins: [editor => {
        mjmlPlugin(editor, {
          resetDevices: false, useCustomTheme: false, hideSelector: true, columnsPadding: ""
        })
        // The plugin omits its default values on export. Those values may differ
        // from inherited mj-head settings (e.g. 13px footer vs 16px global text).
        // Keep the explicit canvas attributes so preview and stored mail agree.
        for (const {id, model} of [...editor.Components.getTypes()]) {
          if (!id.startsWith("mj-") || !model.prototype.getAttrToHTML) continue
          model.prototype.getAttrToHTML = function () {
              const attributes = {...this.get("attributes")}
              delete attributes.style
              delete attributes.id
              return attributes
          }
        }
        this.globals.install(editor)
      }],
      ...(stored.project ? {projectData: stored.project} : {components: this.globals.prepare(this.mjmlInput.value)})
    })
    const editor = this.editor
    editor.on("load", () => {
      this.contentPanel = new ContentPanel(this)
      this.addBlocks()
      this.globals.addBlocks()
      this.globals.hydrate()
      this.addTextActions()
      this.setMode("content")
      editor.UndoManager.clear()
      this.loading = false
      this.ready = true
      this.serialize()
      this.message("Text doppelklicken · Buttons und Bilder anklicken und rechts bearbeiten")
    })
    editor.on("update", () => this.changed())
    editor.on("component:add", component => {
      if (!this.loading && component.get("type") === GLOBAL_BLOCK) this.globals.hydrate(component)
      if (!this.loading && this.mode === "content") this.applyLocks()
    })
    editor.on("component:selected", component => {
      this.contentPanel?.select(component)
    })
    editor.on("component:deselected", () => {
      if (!editor.getSelected()) this.contentPanel?.select(null)
    })
    editor.on("rte:enable", (view) => {
      this.textView = view
      view.el.addEventListener("input", () => this.changed(), {signal: this.abort.signal})
    })
    editor.on("rte:disable", () => { this.textView = null })
    this.el.addEventListener("click", event => {
      const mode = event.target.closest("button[data-mode]")
      if (mode) this.sync(false).then(() => this.setMode(mode.dataset.mode)).catch(e => this.fail(e))
      const action = event.target.closest("[data-action]")?.dataset.action
      if (action) this.action(action)
    }, {signal: this.abort.signal})
  }

  addBlocks() {
    const editor = this.editor
    editor.Blocks.getAll().reset()
    const blocks = [
      ["text", "Text", text("Hier steht dein Text.")],
      ["image", "Bild", '<mj-image alt="Bild" />'],
      ["button", "Button", '<mj-button background-color="#102044" color="#ffffff" border="1px solid #b89a56" border-radius="2px" font-family="Georgia, serif" font-size="16px" line-height="22px" inner-padding="12px 24px">Mehr erfahren</mj-button>'],
      ["space", "Abstand", '<mj-spacer height="24px" />'],
      ["divider", "Trennlinie", '<mj-divider border-color="#d1d5db" border-width="1px" />'],
      ["one", "Einspaltig", `<mj-section background-color="#ffffff"><mj-column>${text("Neuer Abschnitt")}</mj-column></mj-section>`],
      ["two", "Zweispaltig", `<mj-section background-color="#ffffff"><mj-column width="50%">${text("Linke Spalte")}</mj-column><mj-column width="50%">${text("Rechte Spalte")}</mj-column></mj-section>`],
      ["hero", "Kopfbild mit Titel", '<mj-hero mode="fixed-height" height="210px" background-color="#102044" vertical-align="bottom" padding="20px"><mj-text color="#ffffff" font-family="Georgia, serif" font-size="32px" line-height="42px" padding="0" padding-top="0" padding-right="0" padding-bottom="0" padding-left="0">Überschrift<br>Untertitel</mj-text></mj-hero>']
    ]
    blocks.forEach(([id, label, content]) => editor.Blocks.add(id, {label, content, select: true}))
    editor.on("block:click", block => {
      if (this.mode !== "layout") return
      const content = block.get("content")
      const selected = editor.getSelected()
      const body = editor.getWrapper().findType("mj-body")[0]
      const rootBlock = /^<mj-(section|hero|wrapper)/.test(content)
      const column = selected?.get("type") === "mj-column" ? selected : selected?.closestType("mj-column")
      const target = rootBlock ? body : column || body?.findType("mj-column")[0]
      if (target) editor.select(target.append(content)[0])
      else this.message("Füge zuerst einen einspaltigen oder zweispaltigen Abschnitt ein.")
    })
  }

  addTextActions() {
    for (const [id, label] of [["normal", "Anrede"], ["orden", "Ordensanrede"]]) {
      this.editor.RichTextEditor.add(`keila-${id}`, {
        icon: label, attributes: {title: label + " einfügen"},
        result: rte => { rte.insertHTML(tokens[id]); this.changed() }
      })
    }
    this.editor.RichTextEditor.add("keila-unsubscribe", {
      icon: "Abmelden", attributes: {title: "Abmeldelink einfügen"},
      result: rte => {
        rte.insertHTML('<a href="{{ unsubscribe_link }}">Von diesen E-Mails abmelden</a>')
        this.changed()
      }
    })
  }

  applyLocks(locked = this.mode === "content") {
    this.editor.UndoManager.skip(() => walk(this.editor.getWrapper(), component => {
      if (component.closestType(GLOBAL_BLOCK)) {
        component.set({editable: false, selectable: false, hoverable: false, draggable: false, droppable: false, removable: false, copyable: false}, {silent: true})
        return
      }
      if (!this.permissions.has(component)) {
        this.permissions.set(component, Object.fromEntries(
          ["draggable", "droppable", "removable", "copyable"].map(key => [key, component.get(key)])
        ))
      }
      component.set(locked ? {draggable: false, droppable: false, removable: false, copyable: false} : this.permissions.get(component), {silent: true})
    }))
  }

  setMode(mode) {
    this.mode = mode
    this.el.dataset.mode = mode
    this.applyLocks()
    this.contentPanel?.select(this.editor.getSelected())
    this.el.querySelectorAll("button[data-mode]").forEach(button => {
      button.classList.toggle("button--cta", button.dataset.mode === mode)
      button.setAttribute("aria-pressed", String(button.dataset.mode === mode))
    })
  }

  serialize() {
    // The content-mode locks are UI state, not part of the stored document.
    this.applyLocks(false)
    try {
      const json = JSON.stringify({format: FORMAT, project: this.globals.projectData()})
      const mjml = this.globals.exportMjml()
      this.projectInput.value = json
      this.mjmlInput.value = mjml
      return {json_body: json, mjml_body: mjml}
    } finally { this.applyLocks() }
  }

  changed() {
    if (this.loading || this.destroyed) return
    window.setUnsavedReminder?.(true)
    this.message("Ungespeicherte Änderungen")
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.sync(false).catch(e => this.fail(e)), 400)
  }

  sync(finishEditing = true) {
    clearTimeout(this.timer)
    this.queue = this.queue.catch(() => {}).then(async () => {
      if (!this.ready || this.destroyed) throw new Error("Der Editor ist noch nicht bereit.")
      await this.contentPanel?.flush()
      const view = this.textView
      if (view?.rteEnabled) {
        if (finishEditing) await view.disableEditing()
        else await view.syncContent()
      }
      if (finishEditing) await this.globals.refresh()
      clearTimeout(this.timer)
      const params = this.serialize()
      const serialized = JSON.stringify(params)
      if (this.lastAcknowledged === serialized) return
      await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error("Keine Bestätigung vom Server. Bitte Verbindung prüfen und erneut speichern.")), 15000)
        this.hook.pushEvent("visual-editor-update", params, reply => {
          clearTimeout(timer)
          reply.ok ? resolve() : reject(new Error("Der Entwurf konnte nicht übernommen werden."))
        })
      })
      this.lastAcknowledged = serialized
    })
    return this.queue
  }

  guardActions() {
    // LiveView send/schedule events use server-side changeset state. Wait for the
    // atomic editor update acknowledgement before replaying the intended action.
    this.replaying = new WeakSet()
    const intercept = (event, target, replay) => {
      if (this.replaying.has(target)) return
      event.preventDefault()
      event.stopImmediatePropagation()
      if (this.busy) return
      this.busy = true
      this.sync().then(async () => {
        // Even a cached acknowledgement must leave the original submit task.
        // Browsers ignore requestSubmit while a submit dispatch is still active.
        await new Promise(resolve => setTimeout(resolve, 0))
        if (!target.isConnected) throw new Error("Die Seite wurde aktualisiert. Bitte die Aktion erneut ausführen.")
        this.replaying.add(target)
        try { replay() } finally { this.replaying.delete(target) }
      }).catch(e => this.fail(e)).finally(() => { this.busy = false })
    }
    document.addEventListener("submit", event => {
      const form = event.target
      if (form === this.el.closest("form") || ["send-preview", "schedule"].includes(form.getAttribute("phx-submit"))) {
        intercept(event, form, () => form.requestSubmit(event.submitter || undefined))
      }
    }, {capture: true, signal: this.abort.signal})
    document.addEventListener("click", event => {
      const target = event.target.closest('[phx-click="send"]')
      if (target) intercept(event, target, () => target.click())
    }, {capture: true, signal: this.abort.signal})
  }

  async action(action) {
    try {
      if (!this.ready) return
      if (action === "undo" || action === "redo") {
        await this.sync()
        this.editor.UndoManager[action]()
      } else if (action === "desktop" || action === "mobile") {
        this.editor.setDevice(action === "desktop" ? "Desktop" : "Mobil")
      } else if (action === "image") {
        this.chooseImage()
      } else if (action === "refresh-blocks") {
        await this.sync()
        this.message("Globale Inhaltsblöcke sind aktuell.")
      } else if (action === "preview") {
        await this.sync()
        // This is Keila's actual Liquid/MRML server preview, not a second renderer.
        this.el.dispatchEvent(new CustomEvent("x-toggle-preview", {bubbles: true}))
      }
    } catch (error) { this.fail(error) }
  }

  chooseImage() {
    const selected = this.editor?.getSelected()
    const component = selected?.get("type") === "mj-hero" ? selected :
      selected?.get("type") === "mj-image" ? selected : selected?.closestType("mj-hero")
    if (!component) {
      this.editor?.AssetManager.close()
      this.message("Wähle zuerst ein Bild oder das Kopfbild aus.")
      return
    }
    if (this.imageDialogOpen) return
    const dialog = document.querySelector("[data-dialog-for=image]")
    if (!dialog) return
    this.imageDialogOpen = true
    const isHero = component.get("type") === "mj-hero"
    const attrs = component.getAttributes()
    const currentSrc = isHero ? component.getStyle()["background-url"] || attrs["background-url"] : attrs.src
    const apply = event => {
      this.imageDialogOpen = false
      this.editor.AssetManager.close()
      const {src, alt, width, cancel} = event.detail
      if (cancel || !src) return
      if (!/^https?:\/\//i.test(src) && !/^\/(?!\/)/.test(src)) {
        this.message("Bitte eine HTTPS-Bildadresse verwenden.")
        return
      }
      if (isHero) component.addStyle({"background-url": src})
      else {
        component.set("src", src)
        component.addAttributes({src, alt: alt || ""})
        // MJML image attributes are also mirrored into the plugin's style model;
        // updating only attributes leaves the old src in the serialized export.
        component.addStyle({src, alt: alt || "", ...(Number(width) > 0 ? {width: `${Number(width)}px`} : {})})
      }
      this.changed()
    }
    window.addEventListener("update-image", apply, {once: true, signal: this.abort.signal})
    dialog.dispatchEvent(new CustomEvent("x-show", {detail: {src: currentSrc || "", alt: attrs.alt || ""}}))
  }

  message(text) { this.el.querySelector(".visual-message").textContent = text }
  fail(error) { this.message(error.message || "Der Editor konnte nicht geladen werden.") }
  destroy() {
    this.destroyed = true
    this.abort.abort()
    clearTimeout(this.timer)
    this.editor?.destroy()
  }
}
