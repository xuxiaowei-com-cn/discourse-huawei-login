# frozen_string_literal: true

require "base64"
require "json"
require "net/http"
require "openssl"
require "uri"

module HuaweiLogin
  # 校验华为 Account Kit 返回的 ID Token。
  #
  # 只做本地验签：从华为 JWKS 取公钥，校验 iss / aud / exp / iat / nonce，再取出 sub（UnionID）。
  # 不换授权码，因此插件不需要 client_secret；这也让同一个论坛可以服务多个 App 版本 / 平台。
  class IdToken
    class Error < StandardError
      attr_reader :reason

      def initialize(reason, message = nil)
        @reason = reason
        super(message || reason.to_s)
      end
    end

    JWKS_URL = "https://oauth-login.cloud.huawei.com/oauth2/v3/certs"
    JWKS_CACHE_KEY = "huawei_login:jwks"
    ISSUER = "https://accounts.huawei.com"
    ALLOWED_ALGORITHMS = %w[RS256 PS256].freeze
    # ID Token 从签发到换 key 的窗口；Account Kit 的 ID Token 不会长期有效，
    # 这里只放宽 5 分钟，超过就要求重新授权。
    MAX_IAT_AGE = 5.minutes
    # Android Account Kit 没有 nonce 参数：没有 nonce 的 Token 只能放宽到 2 分钟，
    # 并配合 NativeController 的一次性 token 缓存防重放。
    MAX_IAT_AGE_WITHOUT_NONCE = 2.minutes

    class << self
      def verify(token, client_ids:, nonce:, allow_missing_nonce: false)
        header, payload, signing_input, signature = decode(token)
        alg = header["alg"].to_s
        raise Error.new(:unsupported_algorithm) if ALLOWED_ALGORITHMS.exclude?(alg)

        key = public_key_for(header["kid"].to_s)
        raise Error.new(:signature) unless verify_signature(key, alg, signing_input, signature)

        raise Error.new(:issuer) unless payload["iss"].to_s == ISSUER
        audiences = Array(payload["aud"]).map(&:to_s)
        if (audiences & Array(client_ids).map(&:to_s)).empty?
          # 把实际 aud 带进日志：鸿蒙是 OAuth Client ID，安卓 HMS Account Kit 是 AGC APP ID，
          # 两者混用时只看 invalid_token 无法定位。
          raise Error.new(:audience, "aud=#{audiences.inspect}")
        end

        now = Time.now.to_i
        exp = payload["exp"].to_i
        iat = payload["iat"].to_i
        raise Error.new(:expired) if exp <= now
        raise Error.new(:issued_at) if iat <= 0 || iat > now + 60

        token_nonce = payload["nonce"].to_s
        if token_nonce.empty? || token_nonce == "default"
          raise Error.new(:nonce) unless allow_missing_nonce
          raise Error.new(:issued_at) if iat < now - MAX_IAT_AGE_WITHOUT_NONCE.to_i
        else
          raise Error.new(:nonce) unless token_nonce == nonce.to_s
          raise Error.new(:issued_at) if iat < now - MAX_IAT_AGE.to_i
        end
        raise Error.new(:subject) if payload["sub"].to_s.empty?

        payload
      end

      private

      def decode(token)
        parts = token.to_s.split(".")
        raise Error.new(:format) unless parts.length == 3

        header = JSON.parse(base64url_decode(parts[0]))
        payload = JSON.parse(base64url_decode(parts[1]))
        signature = base64url_decode(parts[2])
        [header, payload, "#{parts[0]}.#{parts[1]}", signature]
      rescue JSON::ParserError, ArgumentError
        raise Error.new(:format)
      end

      def base64url_decode(value)
        value = value.to_s.tr("-_", "+/")
        value += "=" * ((4 - value.length % 4) % 4)
        Base64.strict_decode64(value)
      end

      def public_key_for(kid)
        jwk = jwks["keys"].to_a.find { |item| item["kid"].to_s == kid }
        if jwk.nil?
          # 华为轮换公钥时，旧缓存里可能没有新的 kid：强制刷新一次
          jwk = jwks(force: true)["keys"].to_a.find { |item| item["kid"].to_s == kid }
        end
        raise Error.new(:unknown_key) if jwk.nil?

        rsa_from_jwk(jwk)
      end

      def jwks(force: false)
        Discourse.cache.delete(JWKS_CACHE_KEY) if force
        Discourse.cache.fetch(JWKS_CACHE_KEY, expires_in: 1.hour) do
          uri = URI(JWKS_URL)
          request = FinalDestination::HTTP::Get.new(uri)
          response =
            FinalDestination::HTTP.start(
              uri.hostname,
              uri.port,
              use_ssl: uri.scheme == "https",
              open_timeout: 3,
              read_timeout: 5,
              write_timeout: 5,
            ) { |http| http.request(request) }
          raise Error.new(:jwks) unless response.is_a?(Net::HTTPSuccess)

          JSON.parse(response.body)
        end
      rescue FinalDestination::RequestError, JSON::ParserError
        raise Error.new(:jwks)
      end

      def rsa_from_jwk(jwk)
        n = OpenSSL::BN.new(base64url_decode(jwk["n"]), 2)
        e = OpenSSL::BN.new(base64url_decode(jwk["e"]), 2)
        sequence = OpenSSL::ASN1::Sequence.new(
          [OpenSSL::ASN1::Integer.new(n), OpenSSL::ASN1::Integer.new(e)],
        )
        OpenSSL::PKey::RSA.new(sequence.to_der)
      rescue OpenSSL::OpenSSLError, ArgumentError
        raise Error.new(:unknown_key)
      end

      def verify_signature(key, alg, signing_input, signature)
        case alg
        when "RS256"
          key.verify(OpenSSL::Digest.new("SHA256"), signature, signing_input)
        when "PS256"
          key.verify_pss("SHA256", signature, signing_input, salt_length: :digest, mgf1_hash: "SHA256")
        else
          false
        end
      rescue OpenSSL::OpenSSLError
        false
      end
    end
  end
end
