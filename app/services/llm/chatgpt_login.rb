require "net/http"

module Llm
  # "Sign in with ChatGPT": the device-code flow the Codex CLI uses, so a person's ChatGPT plan pays for their agents'
  # model calls. Canine runs on a server, so the browser flow's localhost redirect can't work: instead the person opens
  # auth.openai.com/codex/device, enters a code, and Canine polls until they have.
  #
  #   login = Llm::ChatgptLogin.start            # => { device_auth_id:, user_code:, interval: }
  #   Llm::ChatgptLogin.poll(login)              # => nil while waiting, then the tokens
  #   Llm::ChatgptLogin.refresh(refresh_token)   # => fresh tokens
  module ChatgptLogin
    ISSUER = "https://auth.openai.com".freeze
    CLIENT_ID = "app_EMoamEEZ73f0CkXaXp7hrann".freeze # the Codex CLI's
    VERIFICATION_URL = "#{ISSUER}/codex/device".freeze
    EXPIRES_IN = 15.minutes # how long a code can be entered

    class Error < Llm::Error; end
    Tokens = Struct.new(:access_token, :refresh_token, :id_token, :expires_at, :account_id, :email, keyword_init: true)

    def self.start
      json = post_json("/api/accounts/deviceauth/usercode", { client_id: CLIENT_ID })
      { device_auth_id: json.fetch("device_auth_id"), user_code: json["user_code"] || json.fetch("usercode"),
        interval: [ json["interval"].to_i, 5 ].max }
    end

    # nil until the person has entered the code (403/404 mean "not yet")
    def self.poll(login)
      response = request("/api/accounts/deviceauth/token", { device_auth_id: login[:device_auth_id], user_code: login[:user_code] }.to_json,
                         "Content-Type" => "application/json")
      return nil if %w[403 404].include?(response.code)

      json = parse(response)
      exchange(json.fetch("authorization_code"), json.fetch("code_verifier"))
    end

    def self.refresh(refresh_token)
      json = post_json("/oauth/token", { client_id: CLIENT_ID, grant_type: "refresh_token", refresh_token: })
      tokens(json, refresh_token:)
    end

    def self.exchange(code, code_verifier)
      body = URI.encode_www_form(grant_type: "authorization_code", client_id: CLIENT_ID, code:, code_verifier:,
                                 redirect_uri: "#{ISSUER}/deviceauth/callback")
      tokens(parse(request("/oauth/token", body, "Content-Type" => "application/x-www-form-urlencoded")))
    end

    def self.tokens(json, refresh_token: nil)
      access = json.fetch("access_token")
      id_claims = claims(json["id_token"])
      auth = id_claims["https://api.openai.com/auth"] || claims(access)["https://api.openai.com/auth"] || {}
      Tokens.new(access_token: access, refresh_token: json["refresh_token"].presence || refresh_token, id_token: json["id_token"],
                 expires_at: (exp = claims(access)["exp"]) ? Time.zone.at(exp) : 1.hour.from_now,
                 account_id: auth["chatgpt_account_id"],
                 email: id_claims["email"] || id_claims.dig("https://api.openai.com/profile", "email"))
    end

    # A JWT's payload, unverified: it came straight from OpenAI over TLS, and is only read for the account and expiry
    def self.claims(jwt)
      return {} if jwt.blank?

      JSON.parse(Base64.urlsafe_decode64(jwt.split(".")[1].to_s.then { |s| s + ("=" * (-s.length % 4)) }))
    rescue ArgumentError, JSON::ParserError
      {}
    end

    def self.post_json(path, body)
      parse(request(path, body.to_json, "Content-Type" => "application/json"))
    end

    def self.request(path, body, headers)
      uri = URI("#{ISSUER}#{path}")
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 45) do |http|
        http.post(uri.path, body, headers.merge("Accept" => "application/json"))
      end
    rescue SystemCallError, SocketError, IOError, OpenSSL::SSL::SSLError, Net::OpenTimeout, Net::ReadTimeout => e
      raise Error, "Couldn't reach OpenAI: #{e.message}"
    end

    def self.parse(response)
      json = JSON.parse(response.body.presence || "{}")
      return json if response.is_a?(Net::HTTPSuccess)

      message = json.dig("error", "message") || json["error_description"] || json["error"].presence || json["detail"]
      raise Error, "ChatGPT sign-in failed: #{message.is_a?(String) ? message : "HTTP #{response.code}"}"
    rescue JSON::ParserError
      raise Error, "ChatGPT sign-in failed: HTTP #{response.code}"
    end
  end
end
