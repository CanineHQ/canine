import { Controller } from "@hotwired/stimulus"
import { Turbo } from "@hotwired/turbo-rails"

// Polls the ChatGPT sign-in until the person has entered their code at OpenAI, then goes where the server says
export default class extends Controller {
  static values = { url: String, interval: { type: Number, default: 5000 } }

  connect() {
    this.schedule()
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  schedule() {
    this.timer = setTimeout(() => this.poll(), Math.max(this.intervalValue, 5000))
  }

  async poll() {
    try {
      const response = await fetch(this.urlValue, { headers: { Accept: "application/json" } })
      const json = await response.json()
      if (json.done) return Turbo.visit(json.redirect)
    } catch (error) {
      console.error(error) // a dropped request: try again
    }
    this.schedule()
  }
}
