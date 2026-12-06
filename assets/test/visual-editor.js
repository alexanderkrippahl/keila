import VisualEditor from '../js/campaign-editors/visual/index.js'
import 'grapesjs/dist/css/grapes.min.css'
import '../css/_visual_editor.css'
import template from '../../priv/email_templates/licht-am-stein-guest.mjml?raw'

const area=document.querySelector('#editor')
const initial=area.innerHTML
let instance, saved, acknowledged
function open(data) {
  instance?.destroy()
  area.innerHTML=initial
  area.querySelector('[data-visual-mjml]').value=data?.mjml_body||template
  area.querySelector('[data-visual-project]').value=data?.json_body||'{}'
  instance=new VisualEditor(area,{pushEvent(name,params,callback){
    setTimeout(()=>{acknowledged=structuredClone(params);callback({ok:true})},100)
  }})
}
document.querySelector('#campaign').addEventListener('submit',event=>{
  event.preventDefault()
  saved=Object.fromEntries(new FormData(event.target))
  document.querySelector('#result').textContent=JSON.stringify({saved,acknowledged},null,2)
  document.querySelector('#reopen').disabled=false
  const download=document.querySelector('#download-fixture')
  if(download.href.startsWith('blob:')) URL.revokeObjectURL(download.href)
  download.href=URL.createObjectURL(new Blob([JSON.stringify(saved,null,2)],{type:'application/json'}))
  download.hidden=false
})
document.querySelector('#reopen').onclick=()=>open(saved)
document.querySelector('[data-dialog-for=image]').addEventListener('x-show',event=>{
  document.querySelector('#image-url').value=event.detail.src||''
  document.querySelector('#image-dialog').showModal()
})
document.querySelector('#apply-image').onclick=()=>{
  window.dispatchEvent(new CustomEvent('update-image',{detail:{src:document.querySelector('#image-url').value,alt:'Testbild'}}))
  document.querySelector('#image-dialog').close()
}
open()
