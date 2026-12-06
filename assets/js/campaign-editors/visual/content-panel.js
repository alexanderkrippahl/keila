const escapeText = value => {
  const element = document.createElement("div")
  element.textContent = value
  return element.innerHTML
}

export function normalizeLink(value) {
  value = value.trim()
  if (!value || value === "{{ unsubscribe_link }}") return value
  if (/[<>"\u0000-\u0020]/.test(value)) throw new Error("Bitte eine vollständige Web-, E-Mail- oder Telefonadresse eingeben.")
  if (/^(?:[a-z0-9-]+\.)+[a-z]{2,}(?:[/:?#]|$)/i.test(value)) value = `https://${value}`
  const url = new URL(value)
  if (!["http:", "https:", "mailto:", "tel:"].includes(url.protocol)) throw new Error("Erlaubt sind https://, http://, mailto: und tel:.")
  if (["http:", "https:"].includes(url.protocol) && !url.hostname) throw new Error("Bitte eine vollständige Webadresse eingeben.")
  return value
}

// Content controls stay accessible in both modes. Keep these separate from the
// plugin's layout traits, which hide the button's only href control in content mode.
export default class ContentPanel {
  constructor(visual) {
    this.visual = visual
    this.editor = visual.editor
    this.pending = Promise.resolve()
    this.el = document.createElement("div")
    this.el.className = "visual-content-controls"
    visual.el.querySelector("[data-selection]").after(this.el)
    this.el.addEventListener("input", event => this.edit(event), {signal: visual.abort.signal})
    this.el.addEventListener("keydown", event => {
      // Enter in an inspector field must not submit the whole campaign form.
      if (event.key === "Enter" && event.target.matches("input")) event.preventDefault()
    }, {signal: visual.abort.signal})
    this.editor.on("component:update", component => {
      if (component === this.component || component.closestType("mj-button") === this.component) this.refresh()
    })
    this.editor.on("undo redo", () => this.refresh())
  }

  select(selected) {
    const component = selected?.closestType("keila-global-block") || selected?.closestType("mj-button") || selected
    const type = component?.get("type")
    const kind = type === "keila-global-block" ? "global" : type === "mj-button" ? "button" : type === "link" ? "link" :
      type === "mj-image" ? "image" : type === "mj-hero" ? "hero" : "text"
    const changed = component !== this.component
    this.component = component
    this.el.parentElement.dataset.contentKind = kind
    const titles = {global: "Globaler Inhaltsblock", button: "Button bearbeiten", link: "Link bearbeiten", image: "Bild bearbeiten", hero: "Kopfbild bearbeiten", text: "Inhalt bearbeiten"}
    this.visual.el.querySelector("[data-selection]").textContent = component ? titles[kind] : "Element auswählen"
    if (kind !== this.kind || changed) {
      this.kind = kind
      this.el.innerHTML = kind === "global" ? `
        <p data-global-name></p><p>Dieser Inhalt wird zentral gepflegt. Änderungen gelten für alle noch nicht versendeten Mails, die ihn verwenden.</p>
        <a class="button button--cta" data-edit-global target="_blank" rel="noopener">Zentral bearbeiten</a>
        <button type="button" class="button" data-action="refresh-blocks">Aktualisieren</button>` : kind === "button" || kind === "link" ? `
        <label>${kind === "button" ? "Button-Text" : "Link-Text"}<input type="text" data-content-field="text" autocomplete="off"></label>
        <label>Zieladresse<input type="text" data-content-field="href" placeholder="https://lichtamstein.de" autocomplete="off" spellcheck="false"></label>
        <p>Webadresse, mailto: oder tel:. Änderungen erscheinen direkt in der Mail.</p>
        <p class="visual-field-error" role="alert" hidden></p>` : kind === "image" ? `
        <button type="button" class="button button--cta" data-action="image">Bild ersetzen</button>
        <label>Bildbeschreibung<input type="text" data-content-field="alt"></label>
        <label>Zieladresse (optional)<input type="text" data-content-field="href" placeholder="https://lichtamstein.de" autocomplete="off" spellcheck="false"></label>
        <p class="visual-field-error" role="alert" hidden></p>` : kind === "hero" ? `
        <button type="button" class="button button--cta" data-action="image">Kopfbild ersetzen</button>
        <p>Titel doppelklicken, um den Text zu bearbeiten.</p>` : `
        <p>${component ? "Text doppelklicken, um direkt in der Mail zu schreiben. Einen Link anklicken, um seine Zieladresse zu ändern." : "Wähle einen Text, Button oder ein Bild in der Mail aus. Hier erscheinen die passenden Einstellungen."}</p>
        <p>Mit „Layout gestalten“ kannst du Bausteine hinzufügen, verschieben und gestalten.</p>`
    }
    if (kind === "global") {
      const block = this.visual.globals.blocks.find(block => block.key === component.getAttributes()["data-keila-block"])
      this.el.querySelector("[data-global-name]").textContent = block?.name || "Block nicht gefunden"
      const link = this.el.querySelector("[data-edit-global]")
      link.hidden = !block
      if (block) link.href = this.visual.el.dataset.globalBlocksUrl + "/" + encodeURIComponent(block.id)
    }
    this.refresh()
  }

  refresh() {
    if (!this.component) return
    const fragment = document.createElement("div")
    fragment.innerHTML = this.component.getInnerHTML()
    const values = {text: fragment.textContent, ...this.component.getAttributes()}
    this.el.querySelectorAll("[data-content-field]").forEach(input => {
      if (input !== document.activeElement) input.value = values[input.dataset.contentField] || ""
    })
  }

  edit(event) {
    const input = event.target.closest("[data-content-field]")
    if (!input || !this.component) return
    const component = this.component
    const field = input.dataset.contentField
    let value = input.value
    const error = this.el.querySelector(".visual-field-error")
    try {
      if (field === "href") value = normalizeLink(value)
      input.setCustomValidity("")
      if (error) error.hidden = true
    } catch (reason) {
      const message = reason.message.startsWith("Invalid URL") ? "Bitte eine vollständige Web-, E-Mail- oder Telefonadresse eingeben." : reason.message
      input.setCustomValidity(message)
      error.textContent = message
      error.hidden = false
      return
    }
    this.pending = this.pending.catch(() => {}).then(async () => {
      // Finish the canvas RTE before changing its model; otherwise a later blur
      // writes the old DOM back over the inspector edit.
      const view = this.visual.textView
      if (view?.rteEnabled) await view.disableEditing()
      if (field === "text") {
        component.set("content", "")
        component.components(escapeText(value))
      } else {
        component.addAttributes({[field]: value})
        if (component.get("type").startsWith("mj-")) component.addStyle({[field]: value})
      }
      this.visual.changed()
    })
    this.pending.catch(reason => this.visual.fail(reason))
  }

  async flush() {
    await this.pending
    const invalid = this.el.querySelector("input:invalid")
    if (invalid) {
      invalid.focus()
      throw new Error(invalid.validationMessage)
    }
  }
}
