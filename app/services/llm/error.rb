module Llm
  # Raised by every model client (Llm::OpenRouter, Llm::Chatgpt) when a call fails, so callers rescue one class
  class Error < StandardError; end
end
