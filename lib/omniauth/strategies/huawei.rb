# frozen_string_literal: true

require "omniauth-oauth2"
require "faraday"
require "json"
require "uri"

require_relative "../../huawei_login/phone"

# 华为账号（HUAWEI ID / Account Kit）OAuth 2.0 登录策略，适用于网页应用登录。
#
# 流程：
#   1. 跳转授权页 https://oauth-login.cloud.huawei.com/oauth2/v3/authorize
#      ?response_type=code&access_type=offline&client_id=<APP ID>
#      &redirect_uri=...&scope=openid+profile&state=...
#   2. 回调拿到 code，POST https://oauth-login.cloud.huawei.com/oauth2/v3/token
#      （form-urlencoded：grant_type/code/client_id/client_secret/redirect_uri）
#   3. POST https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo
#      （form-urlencoded：access_token + getNickName=1），拿到 unionID/displayName/headPictureURL
#   4. 只用 unionID 建立/关联 Discourse 账号；openID 只放在 extra 里排查，不作为身份
#
# 身份为什么必须是 unionID：同一个开发者账号下，不同应用（鸿蒙应用、安卓应用）返回的
# unionID 相同，openID 不同。用 openID 会把同一个华为用户在不同应用 / 不同平台上认成多个人。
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
  # 默认申请邮箱：华为返回的 email 会预填到 Discourse 注册表单（result.email），
  # 开启手机号自动注册时也会优先用作账号邮箱；phone 按需追加。
  DEFAULT_SCOPE = "openid profile email"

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
    # 只用 UnionID：鸿蒙 / 安卓、不同应用之间同一个华为用户的值相同。
    # 没有 UnionID 时 raw_info 已经抛错，不会退回 openID。
    raw_info["unionID"]
  end

  info do
    raw = raw_info

    {
      nickname: raw["displayName"],
      name: raw["displayName"],
      image: raw["headPictureURL"],
      email: raw["email"],
      phone: huawei_phone,
    }.compact
  end

  extra do
    raw = raw_info
    { "raw_info" => raw, "open_id" => raw["openID"], "phone" => huawei_phone }
  end

  # 手机号只在授权时申请了 phone scope 才会返回；统一归一化成 E.164。
  def huawei_phone
    return @huawei_phone if defined?(@huawei_phone)

    @huawei_phone =
      HuaweiLogin::Phone.from_raw(
        raw_info,
        default_country_code: SiteSetting.huawei_login_phone_default_country_code,
      )
  end

  def raw_info
    return @raw_info if defined?(@raw_info)

    response = api_http.post("/rest.php?nsp_svc=GOpen.User.getInfo") do |req|
      req.headers["Content-Type"] = "application/x-www-form-urlencoded"
      # getNickName=1：不传 / 传 0 时华为返回的是匿名化账号（如 182******74），
      # 不是昵称；传 1 才会优先返回昵称，没有昵称时再退回匿名账号。
      req.body = URI.encode_www_form(access_token: access_token.token, getNickName: 1)
    end
    data = parse_json(response.body)

    if response.success? && data["error"].blank? && data["unionID"].present?
      @raw_info = data
    else
      message =
        data["error_description"].presence || data["error"].presence ||
          "Huawei userinfo request failed"
      log_warn(
        "userinfo failed: status=#{response.status} error=#{data["error"]} sub_error=#{data["sub_error"]} unionID=#{data["unionID"].present?} #{message}",
      )
      # 有 openID 但没有 unionID：说明应用没有开通 UnionID，或华为返回异常。
      # 不能用 openID 顶替，否则同一用户在不同应用 / 平台会被认成不同的人。
      reason = data["error"].blank? && data["unionID"].blank? ? :huawei_union_id_missing : :huawei_userinfo_error
      raise CallbackError.new(reason, message)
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

  # 默认 openid profile email：email 用于预填注册邮箱 / 自动建号；
  # 开启获取手机号时再自动追加 phone。
  def huawei_scope
    scopes =
      SiteSetting.huawei_login_scope.to_s.split(/\s+/).map(&:strip).reject(&:empty?).uniq
    scopes = DEFAULT_SCOPE.split(/\s+/) if scopes.empty?
    scopes << "phone" if SiteSetting.huawei_login_phone_enabled?

    scopes.uniq.join(" ")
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
