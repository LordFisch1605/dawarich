import { Controller } from "@hotwired/stimulus"

// Reloads the surrounding turbo-frame from urlValue after intervalValue ms.
// The reloaded content carries this controller again only while there is
// something left to watch, so polling stops by itself.
export default class extends Controller {
  static values = { url: String, interval: { type: Number, default: 10000 } }

  connect() {
    this.timer = setTimeout(() => {
      const frame = this.element.closest("turbo-frame")
      if (!frame) return
      if (frame.src) frame.reload()
      else frame.src = this.urlValue
    }, this.intervalValue)
  }

  disconnect() {
    clearTimeout(this.timer)
  }
}
