# frozen_string_literal: true

require "json"

module HuaweiLogin
  # HarmonyOS App Linking 的域名校验文件：https://{域名}/.well-known/applinking.json
  #
  # AGC 的「关联的网址域名」只接受域名，并固定抓取域名根下的这一份文件；文件里用
  # apps[] 声明该域名归属的应用，同一个域名可以挂多个应用（appIdentifier 即 AGC 的 APP ID）。
  #
  # 论坛上的这份文件可以是静态文件，也可以由本插件按名称分组给出：
  #
  #   GET /.well-known/huawei/<名称>/applinking.json
  #
  # 名称与 appIdentifier 来自站点设置 huawei_login_applinking，一行一条：
  #
  #   prod = 6917618784030791853
  #   test, dev = 6917618784030791854, 6917618784030791855
  #   6917618784030791856          # 不写名称 → default
  #
  # - 一行里可以写多个名称（逗号分隔），共享那一行右侧的 appIdentifier；
  # - 一行里可以写多个 appIdentifier（逗号 / 空格分隔），按顺序输出到 apps[]；
  # - 名称大小写不敏感，只允许字母、数字和 . _ -（可以直接写域名）；
  # - 以 # 开头的是注释行。
  #
  # 站点设置是 Discourse 的 list 类型，读回来的值可能是：数组、换行分隔的字符串、
  # 用 | 分隔的字符串（后台列表的存储形式），或 JSON 数组文本（用 API / 控制台按数组写入时）。
  # 这几种形式都能解析，见 normalize_entries。
  module AppLinking
    DEFAULT_NAME = "default"

    # 名称里只允许域名会出现的字符，避免和路径分隔符、查询串混淆。
    NAME_PATTERN = /\A[A-Za-z0-9._-]+\z/
    # 名称、appIdentifier 的分隔符：逗号或空白（| 留给「列表项」分隔，见下）。
    SEPARATOR_PATTERN = /[,\s]+/
    # appIdentifier 是 AGC 的数字应用 ID。
    APP_ID_PATTERN = /\A\d+\z/

    module_function

    # 站点设置 → { "名称" => ["appIdentifier", ...] }
    def parse(raw)
      entries = {}
      normalize_entries(raw).each do |line|
        names, app_ids = split_line(line)
        next if names.empty? || app_ids.empty?

        names.each { |name| entries[name] = (entries[name] || []) | app_ids }
      end
      entries
    end

    # 取某个名称的 appIdentifier 列表；名称不存在或不合法时返回空数组。
    def lookup(raw, name)
      key = normalize_name(name)
      return [] if key.empty?

      parse(raw)[key] || []
    end

    # AGC 要求的 JSON 结构；多个应用就是 apps[] 里的多个元素。
    def payload(app_ids)
      { applinking: { apps: Array(app_ids).map { |id| { appIdentifier: id } } } }
    end

    # 站点设置的几种存储形式 → 一行一条的数组
    def normalize_entries(raw)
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

    # 一行 → [名称数组, appIdentifier 数组]；没有 "=" 时整行都是 appIdentifier，名称取 default。
    def split_line(line)
      text = line.to_s.strip
      return [[], []] if text.empty? || text.start_with?("#")

      name_part, app_id_part = text.split("=", 2)
      name_part, app_id_part = DEFAULT_NAME, name_part if app_id_part.nil?

      names =
        split_tokens(name_part)
          .map { |name| normalize_name(name) }
          .reject(&:empty?)
      app_ids = split_tokens(app_id_part).select { |id| id.match?(APP_ID_PATTERN) }
      [names.uniq, app_ids.uniq]
    end

    def split_tokens(value)
      value.to_s.split(SEPARATOR_PATTERN).map(&:strip).reject(&:empty?)
    end

    # 统一成小写；不合法（含 / 等）时返回空字符串。
    def normalize_name(value)
      name = value.to_s.strip.downcase
      name.match?(NAME_PATTERN) ? name : ""
    end
  end
end
