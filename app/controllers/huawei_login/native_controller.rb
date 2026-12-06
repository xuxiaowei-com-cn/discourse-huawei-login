# frozen_string_literal: true

require "digest"

module HuaweiLogin
  # 原生 App（鸿蒙 / 安卓 Account Kit）使用的登录接口。
  #
  # 两种身份来源：
  #   1. ID Token（App 本地拿到，插件本地验签，不需要 client_secret）
  #   2. 手机号 Authorization Code（App 调 Account Kit「获取手机号」拿到，插件用
  #      Client ID + Client Secret 换 Access Token 再取用户信息，响应同时带 UnionID）
  #
  # 开启 huawei_login_phone_enabled 后，未注册用户会用手机号自动建号并直接签发
  # 用户 API Key；关闭时保持旧行为：未绑定返回 not_linked。
  #
  # 绑定关系由网页华为登录（或「偏好设置 → 关联账号」）写入
  # user_associated_accounts，provider_name = "huawei"，provider_uid = UnionID。
  class NativeController < ::ApplicationController
    requires_plugin "discourse-huawei-login"

    skip_before_action :verify_authenticity_token, raise: false
    skip_before_action :check_xhr, raise: false
    skip_before_action :preload_json, raise: false
    # 这些接口本来就是给未登录的原生 App 调用的：login_required 站点也必须能取
    # status / challenge，否则 App 无法完成登录。真正的身份校验在 create 里。
    skip_before_action :redirect_to_login_if_required, raise: false
    skip_before_action :block_if_requires_login, raise: false
    skip_before_action :redirect_to_profile_if_required, raise: false

    before_action :ensure_native_enabled, only: %i[challenge create]

    Identity = Struct.new(:union_id, :phone, :open_id, :raw, keyword_init: true)

    def status
      native = native_enabled?

      render json: {
        plugin: "discourse-huawei-login",
        version: "0.9.0",
        enabled: SiteSetting.huawei_login_enabled? &&
          (HuaweiLogin::Credentials.any? || native),
        native: native,
        # App 可以据此决定是否展示「一键登录 / 自动注册」入口
        phone: native && phone_login_enabled?,
        bound_only: !HuaweiLogin::PhoneRegistration.available?,
      }
    end

    def challenge
      return render_error("huawei_login.rate_limited", 429) if challenge_rate_limited?

      nonce = SecureRandom.hex(32)
      Discourse.cache.write(nonce_cache_key(nonce), true, expires_in: 5.minutes)
      render json: { nonce: nonce, expires_in: 300 }
    end

    def create
      nonce = params[:nonce].to_s
      unless valid_nonce?(nonce) && Discourse.cache.read(nonce_cache_key(nonce))
        return render_error("huawei_login.nonce_mismatch", 422)
      end
      # 一次性消费：验签失败也不允许同一个 nonce 再试
      Discourse.cache.delete(nonce_cache_key(nonce))

      user = resolve_user(resolve_identity(nonce))
      return render_error("huawei_login.not_linked", 409) if user.nil?

      if user.respond_to?(:suspended?) && user.suspended?
        return render_error("huawei_login.suspended", 403)
      end
      unless user.active? && (!user.respond_to?(:approved?) || user.approved?)
        return render_error("huawei_login.pending_approval", 403)
      end
      if second_factor_enabled?(user)
        return render_error("huawei_login.second_factor_required", 403)
      end

      encrypted = HuaweiLogin::UserApiKeyIssuer.new(user: user, params: params).issue
      render json: { payload: encrypted }
    rescue HuaweiLogin::IdToken::Error => e
      Rails.logger.warn("[huawei-login] ID token rejected: #{e.reason} #{e.message}")
      render_error("huawei_login.invalid_token", 401)
    rescue HuaweiLogin::CodeExchange::Error => e
      Rails.logger.warn("[huawei-login] phone code rejected: #{e.reason} #{e.message}")
      render_error("huawei_login.phone_code_invalid", 401)
    rescue HuaweiLogin::UserApiKeyIssuer::Error => e
      Rails.logger.warn("[huawei-login] API key issue failed: #{e.reason}")
      render_error("huawei_login.#{e.reason}", 422)
    rescue StandardError => e
      Rails.logger.error("[huawei-login] native login failed: #{e.class}: #{e.message}")
      render_error("huawei_login.internal", 500)
    end

    private

    def native_enabled?
      SiteSetting.huawei_login_enabled? && SiteSetting.huawei_login_native_enabled? &&
        allowed_client_ids.any?
    end

    def ensure_native_enabled
      render_error("huawei_login.disabled", 404) unless native_enabled?
    end

    # 手机号授权码换 token 需要 Client Secret；没配完整凭证时不能走手机号链路。
    def phone_login_enabled?
      SiteSetting.huawei_login_phone_enabled? && HuaweiLogin::Credentials.any?
    end

    def phone_authorization_code
      (params[:phone_code].presence || params[:code].presence).to_s
    end

    def resolve_identity(nonce)
      code = phone_authorization_code
      return identity_from_phone_code(code, nonce) if phone_login_enabled? && code.present?

      identity_from_id_token(params[:id_token].to_s, nonce)
    end

    def identity_from_id_token(token, nonce)
      raise HuaweiLogin::IdToken::Error.new(:missing_token) if token.blank?

      payload = consume_id_token!(token, nonce)
      Identity.new(
        union_id: payload["sub"].to_s,
        phone: nil,
        open_id: payload["openid"].to_s,
        raw: payload,
      )
    end

    # 手机号授权码：一次性使用，换到的用户信息同时带 UnionID 和手机号。
    # 如果 App 同时传了 ID Token，要求两者是同一个华为账号，避免把 A 的手机号
    # 绑定到 B 的身份上。
    def identity_from_phone_code(code, nonce)
      replay_key = token_replay_cache_key("code:#{code}")
      raise HuaweiLogin::CodeExchange::Error.new(:code_replayed) if Discourse.cache.read(replay_key)

      exchanged = HuaweiLogin::CodeExchange.call(code)
      Discourse.cache.write(replay_key, true, expires_in: 5.minutes)

      token = params[:id_token].to_s
      if token.present?
        claims = consume_id_token!(token, nonce)
        unless claims["sub"].to_s == exchanged.union_id
          raise HuaweiLogin::IdToken::Error.new(:subject_mismatch)
        end
      end

      Identity.new(
        union_id: exchanged.union_id,
        phone: exchanged.phone,
        open_id: exchanged.open_id,
        raw: exchanged.raw,
      )
    end

    def consume_id_token!(token, nonce)
      replay_key = token_replay_cache_key(token)
      raise HuaweiLogin::IdToken::Error.new(:replayed) if Discourse.cache.read(replay_key)

      payload =
        HuaweiLogin::IdToken.verify(
          token,
          client_ids: allowed_client_ids,
          nonce: nonce,
          allow_missing_nonce: true,
        )
      Discourse.cache.write(replay_key, true, expires_in: 5.minutes)
      payload
    end

    def resolve_user(identity)
      association =
        UserAssociatedAccount.find_by(provider_name: "huawei", provider_uid: identity.union_id)
      return association.user if association&.user

      return nil unless HuaweiLogin::PhoneRegistration.available?
      return nil if identity.phone.blank?

      user =
        HuaweiLogin::PhoneRegistration.register!(
          phone: identity.phone,
          union_id: identity.union_id,
          profile: HuaweiLogin::PhoneRegistration.profile_from_raw(identity.raw),
        )
      return nil if user.nil?

      HuaweiLogin::PhoneRegistration.link!(
        user: user,
        union_id: identity.union_id,
        phone: identity.phone,
        info: association_info(identity),
      )
      user
    end

    def association_info(identity)
      raw = identity.raw || {}
      {
        "email" => raw["email"].presence,
        "name" => raw["displayName"].presence,
        "nickname" => raw["displayName"].presence,
        "image" => raw["headPictureURL"].presence,
      }
    end

    # Discourse 的 2FA 判断在 SecondFactorManager：User 没有 second_factor_enabled?，
    # 旧写法会被 respond_to? 跳过，等于不校验 2FA。
    def second_factor_enabled?(user)
      if user.respond_to?(:has_any_second_factor_methods_enabled?)
        user.has_any_second_factor_methods_enabled?
      elsif user.respond_to?(:second_factor_enabled?)
        user.second_factor_enabled?
      else
        false
      end
    end

    def allowed_client_ids
      configured =
        Array(SiteSetting.huawei_login_native_client_ids)
          .flat_map { |value| value.to_s.split(/[,\s|]+/) }
          .map(&:strip)
          .reject(&:blank?)
      if configured.empty?
        configured = [
          SiteSetting.huawei_login_harmony_client_id,
          SiteSetting.huawei_login_android_client_id,
        ].map(&:to_s).reject(&:blank?)
      end
      configured.uniq
    end

    def valid_nonce?(nonce)
      nonce.match?(/\A[0-9a-f]{64}\z/)
    end

    def token_replay_cache_key(token)
      "huawei_login:token:#{Digest::SHA256.hexdigest(token)}"
    end

    # 每个 IP 每分钟最多取 30 个 challenge；缓存不可用时只记一次、不阻断登录。
    def challenge_rate_limited?
      bucket = Time.now.to_i / 60
      key = "huawei_login:challenge_rate:#{request.remote_ip}:#{bucket}"
      count = Discourse.cache.read(key).to_i + 1
      Discourse.cache.write(key, count, expires_in: 1.minute)
      count > 30
    rescue StandardError
      false
    end

    def nonce_cache_key(nonce)
      "huawei_login:nonce:#{nonce}"
    end

    def render_error(code, status)
      render json: { error: code }, status: status
    end
  end
end
