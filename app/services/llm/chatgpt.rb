require "net/http"

module Llm
  # A client for the ChatGPT plan behind "Sign in with ChatGPT" (Llm::ChatgptLogin): the Codex backend's Responses API.
  # It takes and returns the same chat-completions shapes as Llm::OpenRouter, so the agent loop doesn't care which one
  # it has. Calls are paid by the person's plan, so they cost nothing here (cost_usd 0).
  #
  #   reply = Llm::Chatgpt.new(key).chat(model: "gpt-6.2-sol", messages: [...], tools: [...])
  class Chatgpt
    URL = URI("https://chatgpt.com/backend-api/codex/responses")
    TIMEOUT = 180 # seconds, as for OpenRouter
    REFRESH_BEFORE = 5.minutes # refresh the access token when it's this close to expiring

    class Error < Llm::Error; end

    # key: an AgentProviderKey with provider "chatgpt" (its api_key is the access token, refreshed here as it expires)
    def initialize(key)
      @key = key
    end

    # max_tokens and response_format aren't supported by this endpoint, so they're ignored (every caller that asks for
    # JSON also says so in its prompt, and digs the object out of the reply)
    def chat(model:, messages:, tools: nil, response_format: nil, max_tokens: nil, provider: nil, reasoning: nil) # rubocop:disable Lint/UnusedMethodArgument
      body = request_body(model.delete_prefix("chatgpt/"), messages, tools, reasoning)
      started_at = Time.current
      response = post(body)
      response = post(body, refresh: true) if response.code == "401" # revoked early, or the clock was off
      json = completed_response(response)

      reply = OpenRouter::Reply.new(message(json), usage(json))
      AgentLoop::Trace.record("chatgpt chat", started_at:, request: body, response: json, model:, usage: reply.usage,
                              input: tools.present? ? { messages:, tools: } : messages, output: AgentLoop::Trace.reply(reply.message),
                              warning: ("Cut off at the output cap" if reply.usage[:finish_reason] == "length"),
                              metadata: { reasoning:, finish_reason: reply.usage[:finish_reason] }.compact)
      reply
    rescue Error, Llm::ChatgptLogin::Error, JSON::ParserError, SystemCallError, SocketError, IOError, OpenSSL::SSL::SSLError,
           Net::OpenTimeout, Net::ReadTimeout, Net::HTTPBadResponse => e
      error = e.is_a?(Llm::Error) ? e : Error.new("Couldn't reach ChatGPT: #{e.message}")
      AgentLoop::Trace.record("chatgpt chat", started_at:, request: body, model:, input: messages, error:) if started_at
      raise error
    end

    private

    def post(body, refresh: false)
      @key.fresh_access_token!(force: refresh)
      Net::HTTP.start(URL.host, URL.port, use_ssl: true, read_timeout: TIMEOUT, open_timeout: 15) do |http|
        http.post(URL.path, body.to_json, "Authorization" => "Bearer #{@key.api_key}", "chatgpt-account-id" => @key.external_account_id.to_s,
                                          "Content-Type" => "application/json", "Accept" => "text/event-stream",
                                          "OpenAI-Beta" => "responses=experimental", "originator" => "canine")
      end
    end

    # System messages become the instructions; the rest become Responses input items
    def request_body(model, messages, tools, reasoning)
      system, rest = messages.partition { |m| m[:role].to_s == "system" }
      {
        model:, instructions: system.map { |m| text_of(m[:content]) }.join("\n\n"), input: rest.flat_map { |m| input_items(m) },
        tools: tools.presence&.map { |t| function = t[:function] || t["function"]; { type: "function", **function.to_h.symbolize_keys.slice(:name, :description, :parameters), strict: false } },
        tool_choice: ("auto" if tools.present?), parallel_tool_calls: (true if tools.present?),
        reasoning: (reasoning && reasoning[:enabled] == false ? { effort: "low" } : nil),
        store: false, stream: true
      }.compact
    end

    def input_items(message)
      message = message.to_h.symbolize_keys
      case message[:role].to_s
      when "assistant"
        text = text_of(message[:content])
        [ *(text.present? ? [ { type: "message", role: "assistant", content: [ { type: "output_text", text: } ] } ] : []),
          *Array(message[:tool_calls]).map do |call|
            { type: "function_call", call_id: call["id"] || call[:id], name: call.dig("function", "name") || call.dig(:function, :name),
              arguments: (call.dig("function", "arguments") || call.dig(:function, :arguments)).to_s }
          end ]
      when "tool"
        [ { type: "function_call_output", call_id: message[:tool_call_id], output: text_of(message[:content]) } ]
      else
        [ { role: "user", content: user_parts(message[:content]) } ]
      end
    end

    def user_parts(content)
      return [ { type: "input_text", text: content.to_s } ] unless content.is_a?(Array)

      content.map do |part|
        part = part.to_h.stringify_keys
        if part["type"] == "image_url"
          { type: "input_image", image_url: part.dig("image_url", "url") || part["image_url"] }
        else
          { type: "input_text", text: part["text"].to_s }
        end
      end
    end

    def text_of(content)
      content.is_a?(Array) ? content.filter_map { |p| p.to_h.stringify_keys["text"] }.join("\n") : content.to_s
    end

    # The reply streams as server-sent events; the last one (response.completed) carries the whole response
    def completed_response(response)
      unless response.is_a?(Net::HTTPSuccess)
        json = JSON.parse(response.body.presence || "{}") rescue {}
        message = json.dig("error", "message") || json["detail"]
        raise Error, message.is_a?(String) ? message : "HTTP #{response.code}"
      end

      events = response.body.to_s.each_line.filter_map do |line|
        JSON.parse(line.delete_prefix("data:").strip) if line.start_with?("data:") && line.strip != "data: [DONE]"
      end
      last = events.reverse.find { |e| %w[response.completed response.incomplete response.failed].include?(e["type"]) }
      raise Error, events.find { |e| e["type"] == "error" }&.dig("message") || "ChatGPT ended the reply early" unless last
      raise Error, last.dig("response", "error", "message") || "The model failed" if last["type"] == "response.failed"

      last["response"]
    end

    # The reply as a chat-completions message: its text, its tool calls, and its reasoning summary (for traces)
    def message(json)
      output = Array(json["output"])
      text = output.select { |o| o["type"] == "message" }.flat_map { |o| Array(o["content"]) }.filter_map { |c| c["text"] }.join
      calls = output.select { |o| o["type"] == "function_call" }.map do |o|
        { "id" => o["call_id"], "type" => "function", "function" => { "name" => o["name"], "arguments" => o["arguments"].to_s } }
      end
      reasoning = output.select { |o| o["type"] == "reasoning" }.flat_map { |o| Array(o["summary"]) }.filter_map { |s| s["text"] }.join("\n")
      { "role" => "assistant", "content" => text.presence, "tool_calls" => calls.presence, "reasoning" => reasoning.presence }.compact
    end

    def usage(json)
      usage = json["usage"] || {}
      finish_reason = if json["status"] == "incomplete" && json.dig("incomplete_details", "reason") == "max_output_tokens" then "length"
      elsif Array(json["output"]).any? { |o| o["type"] == "function_call" } then "tool_calls"
      else "stop"
      end
      { input_tokens: usage["input_tokens"].to_i, output_tokens: usage["output_tokens"].to_i, cost_usd: 0.0,
        cached_tokens: usage.dig("input_tokens_details", "cached_tokens").to_i, provider: "ChatGPT", finish_reason: }
    end
  end
end
