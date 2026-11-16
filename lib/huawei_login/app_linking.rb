# frozen_string_literal: true

module HuaweiLogin
  # HarmonyOS App Linking 的域名校验文件：https://{域名}/.well-known/applinking.json
  #
  # AGC 的「关联的网址域名」只接受域名，并固定抓取域名根下的这一份文件；文件里用
  # apps[] 声明该域名归属的应用，同一个域名可以挂多个应用（appIdentifier 即 AGC 的 APP ID）。
  #
  # 插件把这份文件挂在固定路径上，内容来自站点设置 huawei_login_applinking：
  #
  #   GET /.well-known/applinking.json
  #   → {"applinking":{"apps":[{"appIdentifier":"..."},{"appIdentifier":"..."}]}}
  #
  # 设置是 Discourse 的 list 类型（后台一条一个 APP ID），读回来就是竖线拼接的字符串：
  #
  #   "6917618784030791853|6917620407276329361"
  #
  # 只认纯数字的条目，重复的自动去重，顺序保持配置顺序。
  module AppLinking
    # appIdentifier 是 AGC 的数字应用 ID。
    APP_ID_PATTERN = /\A\d+\z/
    # Discourse list 设置的列表项分隔符。
    SEPARATOR = "|"

    module_function

    # 站点设置 → 去重后的 appIdentifier 数组
    def app_ids(raw)
      raw.to_s.split(SEPARATOR).map(&:strip).select { |entry| entry.match?(APP_ID_PATTERN) }.uniq
    end

    # AGC 要求的 JSON 结构；多个应用就是 apps[] 里的多个元素。
    def payload(app_ids)
      { applinking: { apps: Array(app_ids).map { |id| { appIdentifier: id } } } }
    end
  end
end
