export const GLOBAL_BLOCK = "keila-global-block"
const reference = /\{\{\s*blocks\.([a-z][a-z0-9_]*)\s*\}\}/g

export default class GlobalBlocks {
  constructor(visual) {
    this.visual = visual
    this.enabled = visual.el.dataset.globalBlocksEnabled === "true"
    this.blocks = JSON.parse(visual.el.querySelector("[data-global-blocks]")?.value || "[]")
  }

  install(editor) {
    this.editor = editor
    const globals = this
    const baseToHTML = editor.Components.getType("mj-wrapper").model.prototype.toHTML
    editor.Components.addType(GLOBAL_BLOCK, {
      extend: "mj-wrapper",
      isComponent: el => el.tagName === "MJ-WRAPPER" && el.hasAttribute("data-keila-block") ? {type: GLOBAL_BLOCK} : false,
      model: {
        defaults: {name: "Globaler Inhaltsblock", droppable: false, editable: false, stylable: []},
        toHTML(...args) {
          if (globals.exporting) return `{{ blocks.${this.getAttributes()["data-keila-block"]} }}`
          return baseToHTML.apply(this, args)
        }
      }
    })
  }

  markup(key) {
    const block = this.blocks.find(block => block.key === key)
    const fragment = block?.fragment || '<mj-section><mj-column><mj-text color="#b91c1c">Globaler Inhaltsblock fehlt. Bitte zentral prüfen.</mj-text></mj-column></mj-section>'
    return `<mj-wrapper data-keila-block="${key}" padding="0">${fragment}</mj-wrapper>`
  }

  prepare(source) {
    return source.replace(reference, (_, key) => this.markup(key))
  }

  addBlocks() {
    this.editor.Blocks.getAll().filter(block => block.get("keilaGlobal")).forEach(block => this.editor.Blocks.remove(block))
    for (const block of this.blocks) {
      this.editor.Blocks.add(`global-${block.key}`, {
        label: this.escape(block.name), category: "Inhaltsblöcke", content: this.markup(block.key),
        select: true, keilaGlobal: true
      })
    }
  }

  escape(value) {
    const el = document.createElement("span")
    el.textContent = value
    return el.innerHTML
  }

  hydrate(component) {
    const components = component ? [component] : this.editor.getWrapper().findType(GLOBAL_BLOCK)
    const loading = this.visual.loading
    this.visual.loading = true
    try {
      this.editor.UndoManager.skip(() => components.forEach(model => {
        const key = model.getAttributes()["data-keila-block"]
        const block = this.blocks.find(block => block.key === key)
        model.set("name", block ? `Global: ${block.name}` : `Fehlender Block: ${key}`)
        model.components(block?.fragment || '<mj-section><mj-column><mj-text color="#b91c1c">Globaler Inhaltsblock fehlt.</mj-text></mj-column></mj-section>')
      }))
    } finally { this.visual.loading = loading }
    this.visual.applyLocks()
  }

  projectData() {
    const data = JSON.parse(JSON.stringify(this.editor.getProjectData()))
    const strip = value => {
      if (!value || typeof value !== "object") return
      if (value.type === GLOBAL_BLOCK) {
        value.components = []
        value.content = ""
      } else Object.values(value).forEach(strip)
    }
    strip(data)
    return data
  }

  exportMjml() {
    this.exporting = true
    try { return this.editor.runCommand("mjml-code") }
    finally { this.exporting = false }
  }

  async refresh() {
    if (!this.enabled) return
    this.blocks = await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error("Inhaltsblöcke konnten nicht aktualisiert werden. Bitte Verbindung prüfen.")), 15000)
      this.visual.hook.pushEvent("refresh-global-blocks", {}, reply => {
        clearTimeout(timer)
        reply.ok ? resolve(reply.blocks) : reject(new Error("Inhaltsblöcke konnten nicht geladen werden."))
      })
    })
    this.addBlocks()
    this.hydrate()
    this.visual.contentPanel?.select(this.editor.getSelected())
    const missing = this.editor.getWrapper().findType(GLOBAL_BLOCK).find(model => !this.blocks.some(block => block.key === model.getAttributes()["data-keila-block"]))
    if (missing) throw new Error("Ein globaler Inhaltsblock fehlt. Bitte zentral prüfen oder den Block aus der Mail entfernen.")
  }
}
