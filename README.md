# Discourse 华为登录插件

这个插件允许用户使用华为账号（HUAWEI ID，Account Kit）OAuth 2.0 登录 Discourse。

- 登录入口：`/auth/huawei`
- 回调地址：`https://你的论坛域名/auth/huawei/callback`
- 身份标识：**只用 `UnionID`**（不用 `OpenID`）
- 浏览器登录凭证：鸿蒙一套、安卓一套，**填任意一套即可**
- 用户资料：昵称、头像、邮箱（默认 scope 已包含 `profile email`；华为返回的邮箱会自动预填注册表单）
- 手机号：开启后从华为读取手机号；未注册时可用手机号自动建号（0.9.0+）
- 应用内一键登录：默认只对已绑定的用户签发；开启手机号自动注册后，未注册用户也会直接建号

## 身份标识：UnionID，不是 OpenID

同一个华为开发者账号下，同一个华为用户在不同应用里返回的 `UnionID` **相同**，`OpenID` **不同**。
鸿蒙应用和安卓应用也遵循这个规则。

因此：

- 插件只用 `UnionID` 建立 / 关联 Discourse 账号；
- `OpenID` 只放在 `extra` 里供排查，不参与登录；
- 华为没有返回 `UnionID` 时直接登录失败，**不会退回 OpenID**，否则同一个用户在不同应用 / 不同平台上会被认成多个人。

> 请确认华为账号服务里已启用 UnionID；没有 UnionID 的返回无法用于本插件。

## 浏览器登录：鸿蒙 / 安卓两套凭证，任意一套即可

浏览器登录走的是 OAuth 授权码流程，需要一套 **Web / 服务端应用**的 Client ID 与 Client Secret
（手机应用的 Client ID 不能直接当 Web 回调凭证；如果只有手机应用，请在 AGC 里确认它已配置 Web 回调地址，或另建 Web 应用）：

| 配置 | 说明 |
|--|--|
| `huawei_login_harmony_client_id` / `..._secret` | 鸿蒙 Web 应用的凭证 |
| `huawei_login_android_client_id` / `..._secret` | 安卓 Web 应用的凭证 |
| `huawei_login_browser_client` | 两套都填时优先用哪一套（`harmony` / `android`）；选中的那套不完整时自动用另一套 |

规则：

- 只填一套：直接用这一套，不需要改选择项；
- 两套都填：按 `huawei_login_browser_client` 选；如果选中的那套只填了一半，自动退回另一套；
- 两套都没填：浏览器登录不可用。
- 两套各自在华为后台配置的回调地址都必须是 `https://你的论坛域名/auth/huawei/callback`，并且与实际回调完全一致。

> 两套都填时，到底用鸿蒙还是安卓的凭证，**不影响登录的是谁**：UnionID 相同的用户在两边是同一个人。

## 应用内一键登录：默认必须先绑定

插件同时提供**论坛网页登录**与 **App 内原生登录**（0.5.0+，鸿蒙 / 安卓 Account Kit）。网页登录流程是：

1. 用户在 App 里打开论坛授权页；
2. 在论坛页面选择「华为登录」，完成论坛登录；
3. 再授权应用的用户 API 密钥。

默认（未开启手机号自动注册）时，App 内原生一键登录只对**已经在论坛绑定过华为账号**的用户生效：

- 已绑定：按华为 `UnionID` 找到论坛用户，签发用户 API Key；
- 未绑定：原生接口返回 `not_linked`，App 引导用户先走上面的浏览器登录 / 绑定流程。

> 绑定已有论坛账号不需要单独的页面：登录论坛后访问 `/auth/huawei`（或在「偏好设置 → 关联账号」里点华为）
> 会走 Discourse 标准的关联账号流程，插件已实现 `can_connect_existing_user? => true`，
> 把 `provider_uid=UnionID` 关联到当前登录用户。原生一键登录就按这条关联找用户。

## App 内原生登录（鸿蒙 / 安卓 Account Kit）

0.5.0 起提供原生登录接口：App **不打开浏览器**，直接用系统里已登录的华为账号拿 ID Token；
鸿蒙走 `@hms.core.authentication`，安卓走 HMS Account Kit 原生 Activity，
把 ID Token 交给插件验签，插件按 UnionID 找到**已绑定华为**的论坛用户后签发用户 API Key。

### 流程图

```mermaid
sequenceDiagram
  autonumber
  participant U as 用户
  participant App as 论坛坞 App
  participant D as Discourse 论坛
  participant P as discourse-huawei-login
  participant H as 华为 Account Kit

  Note over U,D: 方式一：先在论坛绑定华为（开启手机号自动注册时不是必须）
  U->>D: 登录论坛后访问 /auth/huawei
  D->>H: 浏览器 OAuth 授权（带 phone scope 时返回手机号）
  H-->>D: UnionID / 用户信息 / 手机号
  D->>D: 写入 user_associated_accounts<br/>(provider_uid = UnionID)

  Note over U,App: 绑定完成，或开启手机号自动注册
  U->>App: 点击「华为登录」
  App->>P: GET /huawei-login/status
  P-->>App: native=true / phone=true
  App->>P: POST /huawei-login/challenge
  P-->>App: nonce
  App->>H: 拉起系统华为账号授权
  H-->>App: ID Token（和 / 或手机号 Authorization Code）

  App->>P: POST /huawei-login/user-api-key<br/>(ID Token / phone_code + nonce + RSA 公钥)
  alt 传 phone_code（获取手机号）
    P->>H: 用 Client ID + Secret 换 Access Token
    P->>H: 拉取 UnionID 与手机号
  else 只传 ID Token
    P->>H: 拉取 JWKS 并本地验签
    P->>P: 校验 iss / aud / exp / iat / nonce
  end
  P->>D: 按 UnionID 查已绑定论坛用户

  alt 已绑定，或手机号自动注册已开启
    opt 未注册
      P->>D: 用手机号建号
    end
    P->>D: 创建 UserApiKey
    P-->>App: RSA 加密的 {key, nonce, push, api}
    App->>App: 私钥解密并保存账号
  else 未绑定且无法自动注册
    P-->>App: huawei_login.not_linked
    App->>U: 提示先走论坛绑定流程
  end
```

### 前提：论坛用户必须先绑定华为（除非开启手机号自动注册）

默认情况下原生一键登录**不自动注册、不自动按邮箱关联**。它只查：

```ruby
UserAssociatedAccount.find_by(provider_name: "huawei", provider_uid: union_id)
```

查不到就返回 `huawei_login.not_linked`。绑定关系由网页华为登录（新账号）写入，或由已登录用户
走 Discourse 标准的「关联账号」流程写入；插件已实现 `can_connect_existing_user? => true`。

开启 `huawei_login_phone_enabled` + `huawei_login_phone_auto_register` 后，App 传
`phone_code`（Account Kit 获取手机号返回的授权码）时，查不到账号会直接用手机号建号，
详见下文「获取手机号与自动注册」。

### 插件设置

| 设置 | 说明 |
|--|--|
| `huawei_login_native_enabled` | 打开原生登录接口；总开关 `huawei_login_enabled` 也必须打开 |
| `huawei_login_native_client_ids` | 允许的 ID Token `aud`，列表设置，输入后回车添加，可配开发/测试/生产多个。鸿蒙填 `agconnect-services.json` 的 `appInfos[].client.app_id`；安卓填 Client ID（或 APP ID） |

> **鸿蒙和安卓的 `aud` 不是同一个值**：鸿蒙 ID Token 的 `aud` 是 AGC 的 OAuth Client ID；
> 安卓 HMS Account Kit 的 `aud` 是 AGC 应用信息里的 **APP ID**（例如测试包 `io.xuxiaowei.android.test`
> 的 APP ID 是 `119578923`，而 Client ID 是 `2058960100181179072`）。
> 同一个论坛同时服务两端时，把两端的值（以及 dev / test / prod 各应用的值）都填进去。
> 配置不匹配时返回 `huawei_login.invalid_token`；0.5.1+ 的日志会打印实际 `aud`，例如
> `[huawei-login] ID token rejected: audience aud=["119578923"]`，可直接对照修正。

鸿蒙 App 的 `module.json5` 必须配置 Account Kit 的 `client_id` 元数据；安卓 App 通过
`EntryHuaweiLoginActivity` 调 HMS Account Kit。两端都要在 AGC 里登记对应签名证书的 SHA-256 指纹，
并把**对应的 ID**（鸿蒙 `appInfos[].client.app_id` / 安卓 Client ID 或 APP ID）填进 `huawei_login_native_client_ids`
（**不能只依赖浏览器 Client ID 兜底**）。

### 接口

```text
POST /huawei-login/challenge
  → { "nonce": "<64 位十六进制>", "expires_in": 300 }

POST /huawei-login/user-api-key
  form:
    # 两种身份二选一；也可以同时传（插件会校验 UnionID 是否一致）
    id_token=<Account Kit 返回的 ID Token>
    phone_code=<Account Kit 获取手机号返回的 Authorization Code>
    nonce=<challenge 的 nonce>
    public_key=<App 生成的 RSA 公钥 PEM>
    padding=oaep
    client_id=<App 安装级 client_id，32 位十六进制>
    scopes=read,write,session_info,notifications
    application_name=论坛坞
    push_url=<可选；不传则为空，payload 的 push=false>
  → { "payload": "<Base64(RSA 加密的 {key,nonce,push,api})>" }
```

错误：

| error | 含义 |
|--|--|
| `huawei_login.disabled` | 原生登录未开启 |
| `huawei_login.nonce_mismatch` | nonce 缺失 / 已消费 / 格式不对 |
| `huawei_login.invalid_token` | ID Token 验签、`aud`、`iss`、`exp`、`nonce` 任一项失败，或 Token 已重放 |
| `huawei_login.phone_code_invalid` | 手机号授权码无效 / 已使用 / UnionID 与 ID Token 不一致 |
| `huawei_login.not_linked` | 该 UnionID 没有绑定论坛用户（且未开启手机号自动注册） |
| `huawei_login.second_factor_required` | 论坛账号启用了 2FA，原生一键不绕过 |
| `huawei_login.pending_approval` / `suspended` | 账号待审核 / 已停用 |
| `huawei_login.scopes_not_allowed` | 请求的 scope 不在站点白名单 |

`GET /huawei-login/status` 返回插件版本、`enabled`、`native`、`phone`、`bound_only`：

- `native=true` 时才显示原生登录入口；
- `phone=true` 表示服务端已能处理 `phone_code`（已开启获取手机号且配了 Client Secret）；
- `bound_only=false` 表示未注册用户会被自动建号；`true` 时未绑定只会返回 `not_linked`。

### 安全口径

- 只信验签后的 ID Token；`sub` 是 UnionID，`OpenID` 不参与身份。
- challenge 一次性、5 分钟过期；鸿蒙 ID Token 的 `nonce` 必须与 challenge 相同。
- 安卓 Account Kit 没有 nonce 参数：允许 `nonce` 缺失 / `default` 的 ID Token，但要求 `iat`
  不超过 2 分钟，并按 Token 哈希做一次性缓存防重放。
- 验签只用华为公开 JWKS，不需要 client_secret；只有手机号授权码换 token 才需要。
- 默认只给已绑定用户签发；开启手机号自动注册后，才会用华为服务端返回的手机号建号。
- 2FA 用户直接拒绝，避免绕过。

## 获取手机号与自动注册（0.9.0+）

开启「获取手机号」后，插件会在授权时自动追加 `phone` scope，从华为返回的手机号里读取
`mobileNumber` / `purePhoneNumber`，归一化成 E.164（如 `+8613800138000`）。
如果这个华为用户在本论坛还没有账号，直接用手机号建号，不再让用户填注册表单。

### 设置

| 设置 | 说明 |
|--|--|
| `huawei_login_phone_enabled` | 获取手机号总开关：授权时追加 `phone` scope，并从 userinfo 读取手机号 |
| `huawei_login_phone_auto_register` | 未注册时用手机号自动建号（默认开） |
| `huawei_login_phone_email_domain` | 合成邮箱的域名：`<手机号>@<域名>`，默认 `163.com`（真实域名） |
| `huawei_login_phone_default_country_code` | 华为返回的号码不带国家码时补全用的国家码，默认 `86` |

> 华为要求应用先在 AGC 申请 **phone（获取您的手机号）** 权限。没有申请时，授权可能报错，
> 或者 userinfo 里根本不带手机号——后者不会阻断登录，只是回退到普通注册页。
> 开启后 `huawei_login_scope` 不需要手动加 `phone`，插件会自动追加。

### 手机号格式

华为返回的号码格式不统一，插件统一存 E.164：

| 华为返回 | 归一化后 | 场景 |
|--|--|--|
| `13000000000` | `+8613000000000` | 中国大陆账号 + 大陆号码（省略区号） |
| `0085261234567` | `+85261234567` | 其它地区（00 + 国际区号） |
| `+86 138-0013-8000` | `+8613800138000` | 带分隔符 |
| `191******08` | 丢弃 | 一键登录返回的打码号码，不能用于注册 |

优先用 `purePhoneNumber` + `phoneCountryCode`，缺失时才解析 `mobileNumber` / `loginMobileNumber`。

### 邮箱规则

Discourse 账号必须有唯一邮箱。自动建号时按顺序取：

1. 华为 `email` scope 返回的邮箱（格式合法、没有被其他账号占用）；
2. 手机号合成邮箱：`8613800138000@163.com`。

> 默认 `huawei_login_scope` 是 `openid profile email`，华为返回的邮箱会自动预填到注册表单，
> 开启手机号自动注册时也会优先用它建号。如果应用没有开通邮箱权限，把 `email` 从 scope 里去掉即可。

默认域名 `163.com` **是真实邮箱域名**，不是保留占位域名：

- Discourse 会真的尝试向 `<手机号>@163.com` 投递欢迎信、通知等邮件，可能退信，也可能落到
  别人注册的 163 邮箱；
- 这类账号因此不适合走「邮件找回密码」；用户应始终用华为登录；
- 不希望发信时，把 `huawei_login_phone_email_domain` 改成保留域名（如 `phone.invalid`，
  Discourse 不会投递），或换用自己的域名并配置好收信。

自动建号还会：

- 优先用华为昵称做用户名，没有昵称时用 `hw_<手机号后四位>`（**不会把完整手机号当用户名**）；
- 把手机号写进 `user.custom_fields["huawei_phone"]` 和关联账号的 `info["phone"]`；
- 手机号已由华为验证，因此账号创建后直接激活；站点开启「必须审核用户」时仍会进入审核队列。

### 网页 OAuth

1. `/auth/huawei` 的授权 URL 自动带 `phone` scope；
2. 回调拿到 userinfo 后，`HuaweiLogin::Phone.from_raw` 归一化手机号；
3. 如果没有关联账号且手机号可用，`HuaweiLogin::PhoneRegistration` 直接建号，
   回调控制器走登录分支，用户不再看到注册表单；
4. 自动建号失败（邀请制、关闭注册、邮箱 / 用户名冲突）时静默回退到 Discourse 标准注册页。

### App 原生

App 调 Account Kit「获取手机号」拿到 **Authorization Code** 后，把它作为 `phone_code` 传给
`/huawei-login/user-api-key`：

```text
POST /huawei-login/user-api-key
  form:
    phone_code=<Account Kit 获取手机号返回的 Authorization Code>
    nonce=<challenge 的 nonce>
    public_key=...
    padding=oaep
    client_id=...
    scopes=...
    application_name=论坛坞
  → { "payload": "..." }
```

说明：

- `phone_code` 由插件用配置里的 Client ID / Client Secret 换 Access Token，再调
  `GOpen.User.getInfo`，响应同时带 **UnionID 和手机号**，一次请求就能确定「是谁」和「手机号」；
- 授权码只对签发它的应用有效，插件会按 `huawei_login_browser_client` 的顺序**逐套尝试**
  鸿蒙 / 安卓凭证；
- 如果同时传 `id_token`，插件会校验它与授权码的 UnionID 是否一致，不一致直接拒绝；
- 授权码一次性使用，插件按哈希做 5 分钟重放缓存；
- 原生链路需要至少一套完整的 Client ID + Client Secret；只配 ID Token 的旧 App 仍能登录，
  但拿不到手机号，也就不会自动建号。

### 安全口径

- 手机号必须由华为服务端换取的 userinfo 给出，不接受 App 直接上报的手机号；
- 归一化后再入库，避免 `13800138000` 与 `+8613800138000` 生成两个账号；
- 已存在的账号不会被手机号覆盖或合并：只按 UnionID 找关联，查不到才建号；
- 同一手机号之前自动建过号但关联丢失时，会复用该账号，不会重复建号；
- 自动建号受 `allow_new_registrations`、邀请制、全局邀请码、DiscourseConnect 约束。

## 鸿蒙应用链接（App Linking）校验文件

AGC 校验「应用链接」时只认域名根下这一份文件：

```text
https://{域名}/.well-known/applinking.json
→ {"applinking":{"apps":[{"appIdentifier":"<AGC 的 APP ID>"}]}}
```

同一个域名可以挂多个应用，就是 `apps[]` 里放多个 `appIdentifier`。插件直接在固定路径上提供它：

```text
GET /.well-known/applinking.json
```

站点设置 `huawei_login_applinking` 是一个列表：**点「添加条目」，一条填一个 APP ID**，
加几条就是几个应用（生产 / 测试 / 开发都放进来）：

```text
6917618784030791853
6917620407276329361
6917620374557424045
```

> 不要用控制台按数组赋值（`SiteSetting.set(..., ["…", "…"])`）：那样存进去的是
> 一串 `["…", "…"]` 文本，后台列表里只会显示成一条。真要在命令行写，用竖线拼接：
> `SiteSetting.set(:huawei_login_applinking, "6917618784030791853|6917620407276329361")`。

- 只接受纯数字的 AGC APP ID，不是纯数字的条目会被忽略；
- 输出顺序与设置顺序一致，重复的值自动去重；
- 一条都没配 → `404 {"error":"applinking_not_configured"}`；
- 命中 → `Cache-Control: public, max-age=300`（改完设置最多 5 分钟生效）；
- 与 `huawei_login_enabled` 无关、也不需要登录：AGC 是匿名抓取，关掉登录也要能取到。

验证：

```shell
curl -sS https://你的论坛域名/.well-known/applinking.json
# {"applinking":{"apps":[{"appIdentifier":"6917618784030791853"},{"appIdentifier":"6917620407276329361"}]}}
```

> 如果站点上还放着静态文件 `public/.well-known/applinking.json`，Discourse 的 nginx 会先命中它，
> 这个路由就不生效了——两种方式留一种即可。

## 安装

```shell
cd /var/www/discourse/plugins
git clone https://cnb.cool/xuxiaowei.com.cn/discourse-huawei-login.git
```

重启容器：

```shell
docker restart discourse-web-1
```

只改了 Ruby 代码（没有前端资源变更）时，可以只重启应用进程，快很多：

```shell
docker exec discourse-web sv restart unicorn
```

## 华为账号服务配置

### 1. 创建应用并开通 Account Kit

1. 登录 [AppGallery Connect](https://developer.huawei.com/consumer/cn/service/josp/agc/index.html)；
2. 创建项目和应用（浏览器登录要用 Web / 服务端应用，或确认应用已配置 Web 回调地址），记录 **Client ID** 与 **Client Secret**；
3. 在 构建 → 认证服务（或者 API 管理）中开通 **Account Kit（华为账号）**；
4. 确认已启用 UnionID。

鸿蒙应用与安卓应用可以各建一个，也可以只建其中一个；浏览器登录只需要其中一套凭证。

### 2. 配置回调地址

在华为账号服务的 OAuth 配置里填写：

```text
https://你的论坛域名/auth/huawei/callback
```

必须和 Discourse 实际回调地址完全一致，否则授权会失败。两套凭证各自的回调地址都要配。

### 3. 申请 scope

| scope | 用途 |
|---|---|
| `openid` | 登录必需，返回 `UnionID` / `OpenID` |
| `profile` | 昵称、头像（`displayName`、`headPictureURL`） |
| `email` | 邮箱（授权页会向用户申请邮箱；自动预填注册表单，手机号自动建号时优先用作账号邮箱） |
| `phone` | 手机号（`mobileNumber` / `purePhoneNumber`），用于自动注册 |

插件默认 `openid profile email`：`profile` 提供昵称头像，`email` 提供邮箱（预填注册表单、自动建号时优先使用）。
如果应用没有开通邮箱权限，把 `email` 从 `huawei_login_scope` 里去掉。

## Discourse 设置

后台 → 插件 → 华为登录 → 设置（或 后台 → 设置 → 登录与认证）：

| 设置 | 说明 |
|---|---|
| `huawei_login_enabled` | 总开关 |
| `huawei_login_harmony_client_id` / `..._secret` | 鸿蒙应用凭证（与安卓二选一） |
| `huawei_login_android_client_id` / `..._secret` | 安卓应用凭证（与鸿蒙二选一） |
| `huawei_login_browser_client` | 两套都填时优先用哪一套 |
| `huawei_login_scope` | 授权 scope，空格分隔多个，默认 `openid profile email`；开启获取手机号时自动追加 `phone` |
| `huawei_login_phone_enabled` | 获取手机号：追加 `phone` scope，并从 userinfo 读取手机号 |
| `huawei_login_phone_auto_register` | 未注册时用手机号自动建号（默认开） |
| `huawei_login_phone_email_domain` | 自动建号时合成邮箱的域名，默认 `163.com`（真实域名，会真的尝试投递） |
| `huawei_login_phone_default_country_code` | 手机号不带国家码时补全用的国家码，默认 `86` |
| `huawei_login_applinking` | App Linking 校验文件的 APP ID 列表（每行一个），见上文 |
| `huawei_login_button_title` | 登录按钮文字，默认「华为登录」 |
| `huawei_login_first_on_huawei_device` | 在华为设备上把华为登录排到所有第三方登录的首位，默认开启 |

- 总开关打开，并且至少有一套完整的 Client ID / Secret 时，登录按钮才会出现。

## 华为设备上优先展示

登录页的第三方登录按钮顺序默认由 provider 注册顺序决定，华为通常排在后面。开启
`huawei_login_first_on_huawei_device`（默认开启）后：

- `assets/javascripts/discourse/initializers/huawei-login-order.js` 用 User-Agent
  识别华为系设备（`HUAWEI`、`HONOR`、`HarmonyOS`、`OpenHarmony`、`ArkWeb`、`HMSCore`），
  命中时给 `<html>` 加上 `huawei-device` 类；
- `assets/stylesheets/huawei-login.scss` 用 flex 的 `order: -1` 把
  `#login-buttons .btn-social.huawei` 排到首位。

用 CSS `order` 而不是移动 DOM，好处是登录按钮无论何时渲染都能生效，不依赖渲染时机。
非华为设备、或关闭该设置时，顺序保持 Discourse 默认。

## 登录流程

```text
点击「华为登录」
  → https://oauth-login.cloud.huawei.com/oauth2/v3/authorize
      ?response_type=code
      &access_type=offline
      &client_id=<鸿蒙或安卓任一 Client ID>
      &redirect_uri=.../auth/huawei/callback
      &scope=openid+profile
      &state=...
  → 回调 /auth/huawei/callback?code=...
  → POST https://oauth-login.cloud.huawei.com/oauth2/v3/token
      form: grant_type=authorization_code&code=...&client_id=...&client_secret=...&redirect_uri=...
  → POST https://account.cloud.huawei.com/rest.php?nsp_svc=GOpen.User.getInfo
      form: access_token=<user_access_token>&getNickName=1
  → 用 UnionID 建立/关联 Discourse 账号（没有 UnionID 直接失败）
```

## 账号、邮箱与绑定

- 华为返回的 `UnionID` 是唯一身份；`OpenID` 只用于排查。
- 只有申请了 `email` scope 才会返回邮箱；插件不会把华为返回的邮箱当作已验证邮箱去**关联已有账号**（`primary_email_verified?` 返回 `false`），避免账号被接管。
- 没有邮箱、也没开启手机号自动注册时，用户首次登录会进入注册页填写并验证邮箱。
- 开启手机号自动注册后，未注册的华为用户直接用手机号建号（邮箱见上文「邮箱规则」），不再进入注册页。
- 应用内一键登录默认只对已绑定华为的论坛用户开放；未绑定时返回 `not_linked`，引导走浏览器登录 / 绑定。开启手机号自动注册并传 `phone_code` 时，未注册用户会直接建号。
- 已登录用户可以在 Discourse 的「偏好设置 → 关联账号」里绑定 / 解绑华为；插件已打开 `can_connect_existing_user?`。

## 常见问题

**登录按钮不显示？**
确认总开关已打开，并且至少有一套完整的 Client ID / Client Secret（鸿蒙或安卓）。

**授权后报 `error: 1101`？**
参数或凭证错误，常见原因是 Client Secret 填错、回调地址与华为后台配置不一致，日志里会有 `error_description`。

**登录报 `huawei_union_id_missing`？**
华为没有返回 `UnionID`。确认应用已启用 UnionID；本插件不会退回 `OpenID`。

**没有昵称/头像？**
授权时没有 `profile` scope，或应用未开通该权限；检查 `huawei_login_scope`。

**没有邮箱？**
默认已申请 `email` scope；仍没有邮箱时，可能是应用未开通邮箱权限，或该华为账号本身没有绑定邮箱。

**日志排查**
搜索 `[huawei-login]`，插件会记录 token/userinfo 请求失败的原因（含 `error`、`sub_error`）。

## 文档

- [接入华为账号获取凭证](https://developer.huawei.com/consumer/cn/doc/HMSCore-Guides/web-get-access-token-0000001050048946)
- [获取用户级凭证](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-obtain-user-token)
- [获取华为账号用户信息（头像昵称）](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-get-user-info-get-nickname-and-avatar)
- [获取华为账号用户信息（手机号）](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-get-user-info-get-phone)
- [获取手机号（业务流程与 scope 申请）](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/account-get-phonenumber)

## License

[Apache License 2.0](LICENSE)
