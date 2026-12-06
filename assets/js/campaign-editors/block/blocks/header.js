import EditorJSHeader from "@editorjs/header"

export default class Header extends EditorJSHeader {
  static get sanitize() {
    const rules = super.sanitize
    return {...rules, text: {...rules.text, br: {}}}
  }
}
