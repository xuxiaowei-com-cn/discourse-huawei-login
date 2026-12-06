# frozen_string_literal: true

module HuaweiLogin
  # 华为 Account Kit 返回的手机号格式并不统一，插件统一存成 E.164（+8613800138000）。
  #
  # 华为的格式规则（见 REST API「获取华为账号用户信息-获取手机号」）：
  #   - 中国大陆账号 + 中国大陆号码：省略国际冠码与区号，直接返回 13000000000
  #   - 其它情况：00 + 国际区号 + 号码，如 0085261234567、0079871234560
  #   - 一键登录（quickLoginMobilePhone）还可能返回打码号码，如 191******08
  #
  # 手机号在「未注册时自动建号」里会变成账号标识，所以必须归一化：
  # 同一个号码无论来自网页 OAuth 还是 App 一键登录，都要落到同一个字符串。
  module Phone
    # E.164：+ 加 8-15 位数字，首位不能是 0。
    E164 = /\A\+[1-9]\d{7,14}\z/
    DEFAULT_COUNTRY_CODE = "86"
    # 打码号码（191******08）不能用于注册，出现 * 直接视为无效。
    MASKED = /\*/
    # 华为的号码字段可能带空格、短横线、点或括号。
    SEPARATORS = /[\s\u00A0\-().]/
    # 防御异常超长输入（华为字段长度上限 20，这里留余量）。
    MAX_INPUT_LENGTH = 32

    module_function

    # 从 GOpen.User.getInfo 的响应里取手机号，返回 E.164 或 nil。
    #
    # 优先用 purePhoneNumber + phoneCountryCode：这两个字段不会出现
    # 「0086 开头」与「纯本地号码」的歧义。只有它们缺失时才解析 mobileNumber /
    # loginMobileNumber。
    def from_raw(raw, default_country_code: DEFAULT_COUNTRY_CODE)
      return nil unless raw.respond_to?(:[])

      pure = value(raw, "purePhoneNumber", "pure_phone_number")
      country = value(raw, "phoneCountryCode", "phone_country_code")
      mobile =
        value(raw, "mobileNumber", "mobile_number") ||
          value(raw, "loginMobileNumber", "login_mobile_number")

      if pure.present? && !pure.match?(MASKED)
        normalized =
          normalize(
            "+#{country_digits(country, default_country_code)}#{digits(pure)}",
            default_country_code: default_country_code,
          )
        return normalized if normalized
      end

      mobile.present? ? normalize(mobile, default_country_code: default_country_code) : nil
    end

    # 兼容网页 / 原生两条链路的 auth_token：手机号可能放在 extra["phone"]，
    # 也可能只在 extra["raw_info"] 里（网页策略把整个 userinfo 放进 extra）。
    def from_auth_token(auth_token, default_country_code: nil)
      return nil unless auth_token.respond_to?(:[])

      default_country_code ||= SiteSetting.huawei_login_phone_default_country_code
      extra = auth_token[:extra] || auth_token["extra"] || {}
      raw = extra["raw_info"] || extra[:raw_info] || {}

      from_raw(raw, default_country_code: default_country_code) ||
        normalize(extra["phone"] || extra[:phone], default_country_code: default_country_code)
    end

    # 手机号归一化：接受 +8613800138000 / 008613800138000 / 8613800138000 /
    # 13800138000，输出 +8613800138000；无法识别时返回 nil。
    def normalize(raw, default_country_code: DEFAULT_COUNTRY_CODE)
      text = raw.to_s.strip
      return nil if text.empty? || text.length > MAX_INPUT_LENGTH
      return nil if text.match?(MASKED)
      return nil unless text.match?(/\A\+?[\d\s\u00A0\-().]+\z/)

      text = text.gsub(SEPARATORS, "")
      return nil unless text.match?(/\A\+?\d+\z/)

      if text.start_with?("00")
        text = "+#{text.delete_prefix("00")}"
      end

      e164 =
        if text.start_with?("+")
          "+#{text.delete_prefix("+")}"
        else
          # 没有国际前缀：13 位的 8613800138000 已经带默认区号；
          # 11 位的 13800138000 是本地号码，需要补默认区号。
          country_code = digits(default_country_code)
          return nil if country_code.empty?

          if text.length > 11 && text.start_with?(country_code)
            "+#{text}"
          else
            "+#{country_code}#{text}"
          end
        end

      e164.match?(E164) ? e164 : nil
    end

    def valid?(phone)
      phone.to_s.match?(E164)
    end

    def digits(phone)
      phone.to_s.gsub(/\D/, "")
    end

    # 日志 / 后台展示用，避免把完整手机号写进日志。
    def mask(phone)
      value = digits(phone)
      return nil if value.length < 8

      "+#{value[0, 4]}******#{value[-2, 2]}"
    end

    # 手机号本地部分（用于合成邮箱），带国际区号，例如 8613800138000。
    def email_local_part(phone)
      digits(phone)
    end

    class << self
      private

      def value(raw, *keys)
        keys.each do |key|
          found = raw[key]
          found = raw[key.to_sym] if found.blank?
          return found.to_s.strip if found.present?
        end
        nil
      end

      # phoneCountryCode 是「00 + 国际区号」（0086）；兼容 86 / +86。
      def country_digits(raw, fallback)
        code = raw.to_s.strip
        code = code.delete_prefix("00") if code.start_with?("00")
        code = code.delete_prefix("+") if code.start_with?("+")
        code = code.gsub(/\D/, "")
        code = fallback.to_s.gsub(/\D/, "") if code.empty?
        code
      end
    end
  end
end
