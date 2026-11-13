# frozen_string_literal: true

require "omniauth-oauth2"
require "faraday"
require "json"
require "uri"

# 华为账号（HUAWEI ID / Account Kit）OAuth 2.0 登录策略，适用于网页应用登录。
#
# 流程：
#   1. 跳转授权页 https://oauth-login.cloud.huawei.com/oauth2/v3/authorize
#      ?response_type=code&access_type=offline&client_id=<APP ID>
#      &redirect_uri=...&scope=openid+profile&state=...
#   2. 回调拿到 code，POST https://oauth-login.cloud.huawei.com/oauth2/v3/token
#      （form-urlencoded：grant_type/code/client_id/client_secret/redirect_uri）
#   3. POST https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo
#      （form-urlencoded：access_token），拿到 openID/unionID/displayName/headPictureURL
#   4. 用 unionID（没有时用 openID）建立/关联 Discourse 账号
#
# Docs:
#   https://developer.huawei.com/consumer/cn/doc/HMSCore-Guides/web-get-access-token-0000001050048946
#   https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-obtain-user-token
#   https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-get-user-info-get-nickname-and-avatar
class OmniAuth::Strategies::Huawei < ::OmniAuth::Strategies::OAuth2
  option :name, "huawei"

  AUTHORIZE_URL = "https://oauth-login.cloud.huawei.com/oauth2/v3/authorize"
  TOKEN_URL = "https://oauth-login.cloud.huawei.com/oauth2/v3/token"
  USERINFO_URL = "https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo"
  # 最小权限：openid 用于登录，profile 用于昵称和头像
  DEFAULT_SCOPE = "openid profile"

  def client
    ::OAuth2::Client.new(
      options.client_id,
      options.client_secret,
      site: "https://oauth-login.cloud.huawei.com",
      authorize_url: AUTHORIZE_URL,
      token_url: "/oauth2/v3/token",
    )
  end

  def request_phase
    # authorize_params 会生成并保存 state，只能调用一次
    params = authorize_params.dup
    params[:response_type] = "code"
    params[:access_type] = "offline"
    params[:client_id] = options.client_id
    params[:redirect_uri] = callback_url

    query = URI.encode_www_form(params).gsub("+", "%20")
    redirect "#{AUTHORIZE_URL}?#{query}"
  end

  def authorize_params
    super.tap do |params|
      params[:client_id] = options.client_id
      params[:scope] = huawei_scope
    end
  end

  def build_access_token
    code = request.params["code"].to_s
    raise CallbackError.new(:missing_code, "Missing Huawei authorization code") if code.blank?

    response = http.post("/oauth2/v3/token") do |req|
      req.headers["Content-Type"] = "application/x-www-form-urlencoded"
      req.body =
        URI.encode_www_form(
          grant_type: "authorization_code",
          code: code,
          client_id: options.client_id,
          client_secret: options.client_secret,
          redirect_uri: callback_url,
        )
    end
    data = parse_json(response.body)

    unless response.success? && data["access_token"].present? && data["error"].blank?
      message =
        data["error_description"].presence ||
          data["error"].presence ||
          "Huawei token request failed"
      log_warn(
        "token request failed: status=#{response.status} error=#{data["error"]} sub_error=#{data["sub_error"]} #{message}",
      )
      raise CallbackError.new(:huawei_token_error, message)
    end

    ::OAuth2::AccessToken.from_hash(
      client,
      access_token: data["access_token"],
      refresh_token: data["refresh_token"],
      expires_in: data["expires_in"],
    )
  rescue Faraday::Error => e
    log_warn("token request error: #{e.class}: #{e.message}")
    raise CallbackError.new(:huawei_connection_error, e.message)
  end

  uid do
    raw = raw_info
    raw["unionID"].presence || raw["openID"]
  end

  info do
    raw = raw_info

    {
      nickname: raw["displayName"],
      name: raw["displayName"],
      image: raw["headPictureURL"],
      email: raw["email"],
    }
  end

  extra do
    raw = raw_info
    { "raw_info" => raw, "open_id" => raw["openID"] }
  end

  def raw_info
    return @raw_info if defined?(@raw_info)

    response = api_http.post("/rest.php?nsp_svc=GOpen.User.getInfo") do |req|
      req.headers["Content-Type"] = "application/x-www-form-urlencoded"
      req.body = URI.encode_www_form(access_token: access_token.token)
    end
    data = parse_json(response.body)

    if response.success? && data["error"].blank? &&
         (data["unionID"].present? || data["openID"].present?)
      @raw_info = data
    else
      message =
        data["error_description"].presence || data["error"].presence ||
          "Huawei userinfo request failed"
      log_warn(
        "userinfo failed: status=#{response.status} error=#{data["error"]} sub_error=#{data["sub_error"]} #{message}",
      )
      raise CallbackError.new(:huawei_userinfo_error, message)
    end
  rescue Faraday::Error => e
    log_warn("userinfo request error: #{e.class}: #{e.message}")
    raise CallbackError.new(:huawei_connection_error, e.message)
  end

  def callback_url
    full_host + callback_path
  end

  private

  def http
    @http ||=
      Faraday.new("https://oauth-login.cloud.huawei.com") do |conn|
        conn.options.timeout = 10
        conn.options.open_timeout = 5
      end
  end

  def api_http
    @api_http ||=
      Faraday.new("https://account.cloud.huawei.com") do |conn|
        conn.options.timeout = 10
        conn.options.open_timeout = 5
      end
  end

  # 最小权限：默认 openid profile，需要邮箱时再加上 email
  def huawei_scope
    scopes =
      SiteSetting.huawei_login_scope.to_s.split(/\s+/).map(&:strip).reject(&:empty?).uniq

    scopes.empty? ? DEFAULT_SCOPE : scopes.join(" ")
  end

  def parse_json(body)
    JSON.parse(body.to_s)
  rescue JSON::ParserError
    {}
  end

  def log_warn(message)
    Rails.logger.warn("[huawei-login] #{message}")
  rescue StandardError
    nil
  end
end
