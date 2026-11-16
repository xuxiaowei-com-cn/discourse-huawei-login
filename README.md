# Discourse 华为登录插件

这个插件允许用户使用华为账号（HUAWEI ID，Account Kit）OAuth 2.0 登录 Discourse。

- 登录入口：`/auth/huawei`
- 回调地址：`https://你的论坛域名/auth/huawei/callback`
- 身份标识：**只用 `UnionID`**（不用 `OpenID`）
- 浏览器登录凭证：鸿蒙一套、安卓一套，**填任意一套即可**
- 用户资料：昵称、头像（需要 `profile`），邮箱（需要 `email`）
- 应用内一键登录：**前提是用户已经在论坛绑定过华为账号**，见下文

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

## 应用内一键登录：必须先绑定

插件同时提供**论坛网页登录**与 **App 内原生登录**（0.5.0+，鸿蒙 / 安卓 Account Kit）。网页登录流程是：

1. 用户在 App 里打开论坛授权页；
2. 在论坛页面选择「华为登录」，完成论坛登录；
3. 再授权应用的用户 API 密钥。

App 内原生一键登录只对**已经在论坛绑定过华为账号**的用户生效：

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

  Note over U,D: 前提：先在论坛绑定华为
  U->>D: 登录论坛后访问 /auth/huawei
  D->>H: 浏览器 OAuth 授权
  H-->>D: UnionID / 用户信息
  D->>D: 写入 user_associated_accounts<br/>(provider_uid = UnionID)

  Note over U,App: 绑定完成后才能一键登录
  U->>App: 点击「华为登录」
  App->>P: GET /huawei-login/status
  P-->>App: native=true
  App->>P: POST /huawei-login/challenge
  P-->>App: nonce
  App->>H: 拉起系统华为账号授权
  H-->>App: ID Token

  App->>P: POST /huawei-login/user-api-key<br/>(ID Token + nonce + RSA 公钥)
  P->>H: 拉取 JWKS 并本地验签
  P->>P: 校验 iss / aud / exp / iat / nonce
  P->>D: 按 UnionID 查已绑定论坛用户

  alt 已绑定
    P->>D: 创建 UserApiKey
    P-->>App: RSA 加密的 {key, nonce, push, api}
    App->>App: 私钥解密并保存账号
  else 未绑定
    P-->>App: huawei_login.not_linked
    App->>U: 提示先走论坛绑定流程
  end
```

### 前提：论坛用户必须先绑定华为

原生一键登录**不自动注册、不自动按邮箱关联**。它只查：

```ruby
UserAssociatedAccount.find_by(provider_name: "huawei", provider_uid: union_id)
```

查不到就返回 `huawei_login.not_linked`。绑定关系由网页华为登录（新账号）写入，或由已登录用户
走 Discourse 标准的「关联账号」流程写入；插件已实现 `can_connect_existing_user? => true`。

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
    id_token=<Account Kit 返回的 ID Token>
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
| `huawei_login.not_linked` | 该 UnionID 没有绑定论坛用户 |
| `huawei_login.second_factor_required` | 论坛账号启用了 2FA，原生一键不绕过 |
| `huawei_login.pending_approval` / `suspended` | 账号待审核 / 已停用 |
| `huawei_login.scopes_not_allowed` | 请求的 scope 不在站点白名单 |

`GET /huawei-login/status` 返回插件版本、`enabled`、`native`；App 只应在 `native=true` 时显示入口。

### 安全口径

- 只信验签后的 ID Token；`sub` 是 UnionID，`OpenID` 不参与身份。
- challenge 一次性、5 分钟过期；鸿蒙 ID Token 的 `nonce` 必须与 challenge 相同。
- 安卓 Account Kit 没有 nonce 参数：允许 `nonce` 缺失 / `default` 的 ID Token，但要求 `iat`
  不超过 2 分钟，并按 Token 哈希做一次性缓存防重放。
- 验签只用华为公开 JWKS，不需要 client_secret。
- 只给已绑定用户签发；不自动注册，不按邮箱自动关联。
- 2FA 用户直接拒绝，避免绕过。

## 鸿蒙应用链接（App Linking）校验文件

AGC 校验「应用链接」时只认域名根下这一份文件：

```text
https://{域名}/.well-known/applinking.json
→ {"applinking":{"apps":[{"appIdentifier":"<AGC 的 APP ID>"}]}}
```

同一个域名可以挂多个应用，就是 `apps[]` 里放多个 `appIdentifier`。论坛上这份文件除了直接放静态目录，
也可以由本插件按名称分组给出：

```text
GET /.well-known/huawei/<名称>/applinking.json
```

站点设置 `huawei_login_applinking`，一行一条「名称 = appIdentifier」，名称和 appIdentifier 都可以写多个：

```text
prod = 6917618784030791853
test, dev = 6917618784030791854, 6917618784030791855
6917618784030791856            # 不写名称 → default
```

- 一行里多个名称用逗号分隔，共享那一行右侧的 appIdentifier，适合「测试和开发共用同一批应用」；
- 一行里多个 appIdentifier 用逗号 / 空格分隔，按顺序输出到 `apps[]`；
- `|` 是 Discourse 列表项的分隔符（后台保存后就是这种形式），不要写在名称或 ID 里；换行写法也支持；
- 名称大小写不敏感，只允许字母、数字和 `.` `_` `-`，可以直接写域名（如 `www.xuxiaowei.com.cn`）；
- `#` 开头是注释行；
- 名称没配 → `404 {"error":"applinking_not_found"}`；命中 → `Cache-Control: public, max-age=300`
  （改完设置最多 5 分钟生效）；
- 与 `huawei_login_enabled` 无关、也不需要登录：AGC 是匿名抓取，关掉登录也要能取到。

验证：

```shell
curl -sS https://你的论坛域名/.well-known/huawei/prod/applinking.json
# {"applinking":{"apps":[{"appIdentifier":"6917618784030791853"}]}}
```

> **AGC 只抓根路径**：控制台「关联网址域名」里填的是域名，AGC 固定去
> `https://{域名}/.well-known/applinking.json` 取文件，所以带 `/huawei/prod` 的地址不能直接填进去。
> 要用本插件的分组结果，有两种办法：
> 1. 在 nginx / CDN 里把根路径内部重写到某个名称，例如
>    `location = /.well-known/applinking.json { rewrite ^ /huawei/prod/applinking.json last; }`
>    （按你的 nginx 结构放，位置不对会不生效）；
> 2. 直接把同一份 JSON 放到 `public/.well-known/applinking.json`，不经过插件。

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
| `email` | 邮箱（授权页会向用户申请邮箱） |

插件默认 `openid profile`，即最小可用权限。需要邮箱时在站点设置 `huawei_login_scope` 里加 `email`，并确认应用已开通对应权限。

## Discourse 设置

后台 → 插件 → 华为登录 → 设置（或 后台 → 设置 → 登录与认证）：

| 设置 | 说明 |
|---|---|
| `huawei_login_enabled` | 总开关 |
| `huawei_login_harmony_client_id` / `..._secret` | 鸿蒙应用凭证（与安卓二选一） |
| `huawei_login_android_client_id` / `..._secret` | 安卓应用凭证（与鸿蒙二选一） |
| `huawei_login_browser_client` | 两套都填时优先用哪一套 |
| `huawei_login_scope` | 授权 scope，空格分隔多个，默认 `openid profile` |
| `huawei_login_applinking` | App Linking 校验文件的「名称 = appIdentifier」映射，见上文，支持多个名称 / 多个应用 |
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
- 只有申请了 `email` scope 才会返回邮箱；插件不会把华为返回的邮箱当作已验证邮箱（`primary_email_verified?` 返回 `false`），因此不会用它自动关联已有账号。
- 没有邮箱时，用户首次登录会进入注册页填写并验证邮箱。
- 应用内一键登录只对已绑定华为的论坛用户开放；未绑定时返回 `not_linked`，引导走浏览器登录 / 绑定。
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
授权时没有 `email` scope，或应用未开通邮箱权限；或该华为账号本身没有邮箱。

**日志排查**
搜索 `[huawei-login]`，插件会记录 token/userinfo 请求失败的原因（含 `error`、`sub_error`）。

## 文档

- [接入华为账号获取凭证](https://developer.huawei.com/consumer/cn/doc/HMSCore-Guides/web-get-access-token-0000001050048946)
- [获取用户级凭证](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-obtain-user-token)
- [获取华为账号用户信息（头像昵称）](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/account-api-get-user-info-get-nickname-and-avatar)

## License

[Apache License 2.0](LICENSE)
