# frozen_string_literal: true

require "digest"

module HuaweiLogin
  # 原生 App（鸿蒙 Account Kit）使用的登录接口。
  #
  # 与网页 OAuth 的区别：App 不打开浏览器，直接用系统华为账号拿到 ID Token；
  # 插件本地验签后，按 UnionID 找**已经绑定华为**的论坛用户，再签发用户 API Key。
  #
  # 不自动注册、不自动按邮箱关联网站账号：未绑定时返回 not_linked，由 App 引导用户
  # 先在论坛完成绑定。绑定关系由网页华为登录（或后续的绑定接口）写入
  # user_associated_accounts，provider_name = "huawei"，provider_uid = UnionID。
  class NativeController < ::ApplicationController
    requires_plugin "discourse-huawei-login"

    skip_before_action :verify_authenticity_token, raise: false
    skip_before_action :check_xhr, raise: false
    skip_before_action :preload_json, raise: false

    before_action :ensure_native_enabled, only: %i[challenge create]

    def status
      render json: {
        plugin: "discourse-huawei-login",
        version: "0.5.2",
        enabled: SiteSetting.huawei_login_enabled? &&
          (HuaweiLogin::Credentials.any? || native_enabled?),
        native: native_enabled?,
        bound_only: true,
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

      token = params[:id_token].to_s
      # Android Account Kit 的 ID Token 没有 nonce：允许缺失，但要求 iat 不超过 2 分钟，
      # 并按 token 哈希做一次性缓存，避免同一个 Token 被重复使用。
      replay_key = token_replay_cache_key(token)
      return render_error("huawei_login.invalid_token", 401) if Discourse.cache.read(replay_key)

      payload =
        HuaweiLogin::IdToken.verify(
          token,
          client_ids: allowed_client_ids,
          nonce: nonce,
          allow_missing_nonce: true,
        )
      Discourse.cache.write(replay_key, true, expires_in: 5.minutes)
      union_id = payload["sub"].to_s
      association =
        UserAssociatedAccount.find_by(provider_name: "huawei", provider_uid: union_id)
      return render_error("huawei_login.not_linked", 409) if association.nil? || association.user.nil?

      user = association.user
      return render_error("huawei_login.suspended", 403) if user.respond_to?(:suspended?) && user.suspended?
      unless user.active? && (!user.respond_to?(:approved?) || user.approved?)
        return render_error("huawei_login.pending_approval", 403)
      end
      # Discourse 的 2FA 判断在 SecondFactorManager：User 没有 second_factor_enabled?，
      # 旧写法会被 respond_to? 跳过，等于不校验 2FA。
      second_factor_enabled =
        if user.respond_to?(:has_any_second_factor_methods_enabled?)
          user.has_any_second_factor_methods_enabled?
        elsif user.respond_to?(:second_factor_enabled?)
          user.second_factor_enabled?
        else
          false
        end
      if second_factor_enabled
        return render_error("huawei_login.second_factor_required", 403)
      end

      encrypted = HuaweiLogin::UserApiKeyIssuer.new(user: user, params: params).issue
      render json: { payload: encrypted }
    rescue HuaweiLogin::IdToken::Error => e
      Rails.logger.warn("[huawei-login] ID token rejected: #{e.reason} #{e.message}")
      render_error("huawei_login.invalid_token", 401)
    rescue HuaweiLogin::UserApiKeyIssuer::Error => e
      Rails.logger.warn("[huawei-login] API key issue failed: #{e.reason}")
      render_error("huawei_login.#{e.reason}", 422)
    rescue StandardError => e
      Rails.logger.error("[huawei-login] native login failed: #{e.class}: #{e.message}")
      render_error("huawei_login.internal", 500)
    end

    private

    def native_enabled?
      SiteSetting.huawei_login_enabled? &&
        SiteSetting.huawei_login_native_enabled? &&
        allowed_client_ids.any?
    end

    def ensure_native_enabled
      render_error("huawei_login.disabled", 404) unless native_enabled?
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
