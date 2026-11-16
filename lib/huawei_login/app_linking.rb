# frozen_string_literal: true

require "json"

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
  # 设置是 Discourse 的 list 类型，**每行一个 APP ID**，加多行就是多个应用：
  #
  #   6917618784030791853
  #   6917620407276329361
  #
  # 读回来的值可能是数组、换行 / | 分隔的字符串，或 JSON 数组文本（用 API / 控制台
  # 按数组写入时），三种都能解析；不是纯数字的项会被忽略。
  module AppLinking
    # appIdentifier 是 AGC 的数字应用 ID。
    APP_ID_PATTERN = /\A\d+\z/

    module_function

    # 站点设置 → 去重后的 appIdentifier 数组（保留配置顺序）。
    def app_ids(raw)
      entries(raw).map(&:strip).select { |entry| entry.match?(APP_ID_PATTERN) }.uniq
    end

    # AGC 要求的 JSON 结构；多个应用就是 apps[] 里的多个元素。
    def payload(app_ids)
      { applinking: { apps: Array(app_ids).map { |id| { appIdentifier: id } } } }
    end

    # 站点设置的几种存储形式 → 一项一条的数组
    def entries(raw)
      case raw
      when Array
        raw.map(&:to_s)
      else
        text = raw.to_s
        return [] if text.strip.empty?

        json_array = parse_json_array(text)
        return json_array if json_array

        # | 是 Discourse list 设置的列表项分隔符，换行是手写配置的习惯。
        text.split(/\r?\n|\|/)
      end
    end

    def parse_json_array(text)
      stripped = text.strip
      return nil unless stripped.start_with?("[")

      parsed = JSON.parse(stripped)
      parsed.is_a?(Array) ? parsed.map(&:to_s) : nil
    rescue JSON::ParserError
      nil
    end
  end
end
