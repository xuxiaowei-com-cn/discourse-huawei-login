# frozen_string_literal: true

require "faraday"
require "json"
require "uri"

require_relative "credentials"
require_relative "phone"

module HuaweiLogin
  # 用 Account Kit 返回的 Authorization Code 换取 Access Token，再取华为用户信息。
  #
  # 用于 App 原生「获取手机号」：手机号只能由服务端用 Client ID + Client Secret 换取，
  # ID Token 里没有手机号。响应同时带 UnionID，所以授权码既能证明「是谁」，
  # 也能给出「手机号是多少」。
  #
  # 一个论坛可能同时配置了鸿蒙 / 安卓两套凭证，而 App 的授权码只对签发它的那套应用
  # 有效，因此会按顺序尝试所有完整凭证，直到换到 token 为止。
  class CodeExchange
    class Error < StandardError
      attr_reader :reason

      def initialize(reason, message = nil)
        @reason = reason
        super(message.presence || reason.to_s)
      end
    end

    TOKEN_URL = "https://oauth-login.cloud.huawei.com/oauth2/v3/token"
    USERINFO_URL = "https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo"

    Result =
      Struct.new(:union_id, :open_id, :phone, :raw, :credentials, keyword_init: true)

    class << self
      def call(code, credentials: nil)
        code = code.to_s.strip
        raise Error.new(:code_missing) if code.empty?

        credentials = HuaweiLogin::Credentials.complete if credentials.nil?
        raise Error.new(:credentials_missing) if credentials.empty?

        last_error = nil
        credentials.each do |credential|
          begin
            access_token = request_token(credential, code)
          rescue Error => e
            # 这套凭证不是签发该 code 的应用：换下一套再试。
            last_error = e
            next
          end

          raw = request_userinfo(access_token)
          union_id = raw["unionID"].to_s
          raise Error.new(:union_id_missing) if union_id.empty?

          return Result.new(
            union_id: union_id,
            open_id: raw["openID"].to_s,
            phone:
              Phone.from_raw(
                raw,
                default_country_code: SiteSetting.huawei_login_phone_default_country_code,
              ),
            raw: raw,
            credentials: credential,
          )
        end

        raise(last_error || Error.new(:token_error))
      end

      private

      def request_token(credential, code)
        response =
          connection.post(TOKEN_URL) do |req|
            req.headers["Content-Type"] = "application/x-www-form-urlencoded"
            req.body =
              URI.encode_www_form(
                grant_type: "authorization_code",
                code: code,
                client_id: credential.client_id,
                client_secret: credential.client_secret,
              )
          end
        data = parse_json(response.body)

        unless response.success? && data["access_token"].present? && data["error"].blank?
          raise Error.new(:token_error, error_message(data))
        end

        data["access_token"]
      rescue Faraday::Error => e
        raise Error.new(:connection_error, e.message)
      end

      def request_userinfo(access_token)
        response =
          connection.post(USERINFO_URL) do |req|
            req.headers["Content-Type"] = "application/x-www-form-urlencoded"
            # getNickName=1：没有昵称时返回昵称而不是匿名化手机号。
            req.body = URI.encode_www_form(access_token: access_token, getNickName: 1)
          end
        data = parse_json(response.body)

        unless response.success? && data["error"].blank?
          raise Error.new(:userinfo_error, error_message(data))
        end

        data
      rescue Faraday::Error => e
        raise Error.new(:connection_error, e.message)
      end

      def connection
        Faraday.new do |conn|
          conn.options.timeout = 10
          conn.options.open_timeout = 5
        end
      end

      def error_message(data)
        [
          data["error"],
          data["sub_error"],
          data["error_description"],
        ].map(&:presence).compact.join(" ")
      end

      def parse_json(body)
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        {}
      end
    end
  end
end
