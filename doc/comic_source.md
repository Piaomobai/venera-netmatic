# 漫画源开发

**简体中文** | [English](comic_source.en.md)

## 简介

Venera 是可以从多种来源读取漫画的阅读器。

所有漫画源都用 JavaScript 编写。

Venera 使用 [flutter_qjs](https://github.com/wgh136/flutter_qjs) 作为 JS 引擎，它是 [ekibun](https://github.com/ekibun/flutter_qjs) 版本的分支。

本文说明如何为 Venera 编写漫画源。

## 漫画源列表

Venera 可以在应用内显示漫画源列表。

可以使用以下仓库地址：

```text
https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/index.json
```

该仓库由 Venera 团队维护。

> 上面的链接是原仓库的镜像。要贡献漫画源，请前往[原仓库](https://github.com/venera-app/venera-configs)。

需要提供仓库地址，应用才能加载漫画源列表。该地址应指向一个包含漫画源列表的 JSON 文件。

JSON 文件的格式如下：

```json
[
  {
    "name": "Source Name",
    "url": "https://example.com/source.js",
    "filename": "Relative path to the source file",
    "version": "1.0.0",
    "description": "A brief description of the source"
  }
]
```

`url` 和 `filename` 只需提供其中一个。`description` 字段可选。

## 创建漫画源

### 准备

- 安装 Venera Netmatic。建议用 Flutter 运行项目，便于调试。
- 一个支持 JavaScript 的编辑器。
- 从[这里](https://github.com/venera-app/venera-configs)下载模板和 Venera JavaScript API。

### 开始编写

模板中有详细的注释和示例，编写自己的漫画源时可以参考。

下面简要介绍模板内容：

> 说明：JavaScript API 文档见[这里](js_api.md)。

#### 填写基本信息

```javascript
class NewComicSource extends ComicSource {
    // 说明：标有 [可选] 的字段不使用时应删除

    // 漫画源名称
    name = ""

    // 漫画源的唯一 ID
    key = ""

    version = "1.0.0"

    minAppVersion = "1.0.0"

    // 更新地址
    url = ""
// ...
}
```

这一部分需要：

- 把类名改成你的漫画源名称；
- 填写 name、key、version、minAppVersion 和 url 字段。

注意：

- `class 类名 extends ComicSource` 必须写在同一行，行首不能有空格，且是文件中第一个以 `class` 开头的行；
- `key` 只能包含字母、数字和下划线，不能与已安装的漫画源重复；
- `minAppVersion` 高于当前应用版本时，应用会拒绝加载；
- 更新后的脚本必须保持相同的 `key`，否则更新会失败。

#### init 函数

```javascript
    /**
     * [可选] 初始化函数
     */
    init() {

    }
```

漫画源初始化时会调用该函数，可以在这里做初始化工作。如果 `init` 执行期间有请求连不上、返回 429 或 5xx，应用会在 5 分钟后下次使用该漫画源时（定时任务、下载和 Headless 命令）再调用一次，所以 `init` 应该可以重复执行。

不使用时请删除该函数。

#### 账号

```javascript
// [可选] 账号相关
    account = {
        /**
         * [可选] 用账号和密码登录，返回任意值表示成功
         * @param account {string}
         * @param pwd {string}
         * @returns {Promise<any>}
         */
        login: async (account, pwd) => {

        },

        /**
         * [可选] 在不登录的情况下校验当前保存的会话。
         * 供 Headless 登录和校验使用。会话过期时返回 false；
         * 网络或服务器故障时抛出异常。不要返回账号数据。
         * @returns {Promise<boolean>}
         */
        validateSession: async () => {

        },

        /**
         * [可选] 用 WebView 登录
         */
        loginWithWebview: {
            url: "",
            /**
             * 检查登录状态
             * @param url {string} - 当前 URL
             * @param title {string} - 当前标题
             * @returns {boolean} - 登录成功时返回 true
             */
            checkStatus: (url, title) => {

            },
            /**
             * [可选] 登录成功时的回调
             */
            onLoginSuccess: () => {

            },
        },

        /**
         * [可选] 用 Cookie 登录
         * 说明：不要与 `this.account.login` 同时提供
         */
        loginWithCookies: {
            fields: [
                "ipb_member_id",
                "ipb_pass_hash",
                "igneous",
                "star",
            ],
            /**
             * 校验 Cookie，无效时返回 false。
             *
             * 校验前用 `Network.setCookies` 设置 Cookie。
             * @param values {string[]} - 顺序与 `fields` 相同
             * @returns {Promise<boolean>}
             */
            validate: async (values) => {

            },
        },

        /**
         * 退出登录函数，清除账号相关数据
         */
        logout: () => {

        },

        // {string?} - 注册地址
        registerWebsite: null
    }
```

这一部分可以实现登录、退出登录和注册功能。

不使用时请删除这一部分。

Headless 登录支持密码和 Cookie 两种方式。登录失败时必须抛出异常（在 Headless 中，明确返回 `false` 也按失败处理）。需要 WebView 或其他界面交互时返回 `interaction_required`。logout 可以返回 Promise，Headless 会等它结束后再清除本地会话。输入格式和重试规则见 [Headless 漫画源登录](headless_auth.md)。

#### 发现页

```javascript
    // 发现页列表
    explore = [
        {
            // 页面标题。
            // 标题用于标识页面，必须唯一
            title: "",

            /// multiPartPage、multiPageComicList 或 mixed
            type: "multiPartPage",

            /**
             * 加载函数
             * @param page {number | undefined} - 页码，从 1 开始。`multiPartPage` 类型不传入此参数
             * @returns {{}}
             * - `multiPartPage` 类型返回 {title: string, comics: Comic[], viewMore: PageJumpTarget?}[]
             * - `multiPageComicList` 类型的每一页（从 1 开始）返回 {comics: Comic[], maxPage: number}
             * - `mixed` 类型的每一页（从 1 开始）返回 {data: [], maxPage: number?}，data 是由 Comic[] 或下列对象组成的数组：{title: string, comics: Comic[], viewMore: PageJumpTarget?}
             */
            load: async (page) => {

            },

            /**
             * 仅用于 `multiPageComicList` 类型。
             * 实现了 `load` 函数时，`loadNext` 会被忽略。
             * @param next {string | null} - 下一页标记，第一页为 null
             * @returns {Promise<{comics: Comic[], next: string?}>} - 没有下一页时 next 为 null
             */
            loadNext(next) {},
        }
    ]
```

这一部分可以实现发现页。

一个漫画源可以有多个发现页。

发现页有三种类型：

- multiPartPage：页面包含多个部分，每个部分包含多本漫画。
- multiPageComicList：页面包含多本漫画，逐页加载。
- mixed：页面包含多个部分，每个部分可以是漫画列表，也可以是带标题和“查看更多”按钮的漫画块。

`viewMore` 的写法见[跳转目标](#跳转目标)，不提供时不显示“查看更多”按钮。

旧脚本使用的 `singlePageWithMultiPart` 类型仍可加载，它的 `load` 返回 `{标题: Comic[]}`。新脚本请使用 `multiPartPage`。

#### 分类页

```javascript
    // 分类
    category = {
        /// 分类页标题，用于标识页面，必须唯一
        title: "",
        parts: [
            {
                // 该部分的标题
                name: "Theme",

                // fixed、random 或 dynamic
                // 为 random 时需要提供 `randomNumber` 字段，表示同时显示的数量
                // 为 dynamic 时用 `loader` 代替 `categories`，见下文
                type: "fixed",

                // 同时显示的分类数量
                // randomNumber: 5,

                categories: ["All", "Adventure", "School"],

                // category、search 或 search_with_namespace
                // 为 `category` 时用 categoryComics.load 加载漫画
                // 为 `search` 时用 search.load 加载漫画
                // 为 `search_with_namespace` 时搜索“name:分类”，例如 `Theme:School`
                itemType: "category",

                // [可选] {string[]?} 长度必须与 categories 相同，为每个分类提供加载参数
                categoryParams: ["all", "adventure", "school"],

                // [可选] {string} 不能与 `categoryParams` 同时使用，把所有分类的参数设为该值
                groupParam: null,
            }
        ],
        // 启用排行页
        enableRankingPage: false,
    }
```

分类页包含多个部分，每个部分包含多个分类。

一个漫画源只能有一个分类页。

`categories` 也可以是对象数组，为每个分类单独指定显示文字和[跳转目标](#跳转目标)。此时不需要 `itemType`、`categoryParams` 和 `groupParam`：

```javascript
{
    name: "Theme",
    type: "fixed",
    categories: [
        {
            label: "School",
            target: {
                page: "category",
                attributes: {category: "School", param: "school"},
            },
        },
    ],
}
```

分类需要在运行时生成时，使用 `dynamic` 类型。`loader` 必须同步返回同样格式的数组，不能返回 Promise；数据需要联网获取时，可以在 `init` 中获取并保存：

```javascript
{
    name: "Tags",
    type: "dynamic",
    loader: () => {
        let tags = this.loadData("tags") ?? []
        return tags.map(tag => ({
            label: tag,
            target: {page: "search", attributes: {text: tag}},
        }))
    },
}
```

#### 跳转目标

`viewMore`、分类的 `target` 和 `onClickTag` 的返回值都使用同一种格式（PageJumpTarget）：

```javascript
// 打开搜索结果。options 可选，按 search.optionList 的顺序提供
{page: "search", attributes: {text: "关键词", options: ["0"]}}

// 打开分类漫画页。param 和 options 可选
{page: "category", attributes: {category: "School", param: "school", options: ["newToOld"]}}
```

旧写法仍可使用：对象 `{action: "search", keyword: "关键词"}`、`{action: "category", keyword: "School", param: "school"}`，以及字符串 `search:关键词`、`category:School`、`category:School@school`。字符串写法的关键词中不能包含冒号。

#### 分类漫画页

```javascript
    /// 分类漫画加载相关
    categoryComics = {
        /**
         * 加载某个分类的漫画
         * @param category {string} - 分类名称
         * @param param {string?} - 分类参数
         * @param options {string[]} - 来自 optionList 的选项
         * @param page {number} - 页码
         * @returns {Promise<{comics: Comic[], maxPage: number}>}
         */
        load: async (category, param, options, page) => {

        },
        // 提供分类漫画加载的选项
        optionList: [
            {
                // [可选] 选项标签
                label: "sort",
                // 单个选项用 `-` 分隔值和文字，左边是值，右边是文字
                options: [
                    "newToOld-New to Old",
                    "oldToNew-Old to New"
                ],
                // [可选] {string[]} - 分类名称在列表中时不显示此选项
                notShowWhen: null,
                // [可选] {string[]} - 仅当分类名称在列表中时显示此选项
                showWhen: null
            }
        ],
        /**
         * [可选] 按分类动态提供选项，返回值与 optionList 格式相同。
         * @param category {string}
         * @param param {string?}
         * @returns {Object[] | Promise<Object[]>}
         */
        optionLoader: async (category, param) => {

        },
        // [可选] 排行页，需要同时把 category.enableRankingPage 设为 true
        ranking: {
            // 单个选项用 `-` 分隔值和文字，左边是值，右边是文字
            options: [
                "day-Day",
                "week-Week"
            ],
            /**
             * 加载排行漫画
             * @param option {string} - 来自上面 options 的选项
             * @param page {number} - 页码
             * @returns {Promise<{comics: Comic[], maxPage: number}>}
             */
            load: async (option, page) => {

            },
            /**
             * 用下一页标记加载排行漫画。
             * 实现了 `load` 函数时，此字段会被忽略。
             * @param option {string}
             * @param next {string | null} - 下一页标记，第一页为 null
             * @returns {Promise<{comics: Comic[], next: string?}>}
             */
            loadWithNext: async (option, next) => {

            }
        }
    }
```

用户点击分类后，会显示分类漫画页。

这一部分用于加载某个分类的漫画。

#### 搜索

```javascript
    /// 搜索相关
    search = {
        /**
         * 加载搜索结果
         * @param keyword {string}
         * @param options {(string | null)[]} - 来自 optionList 的选项
         * @param page {number}
         * @returns {Promise<{comics: Comic[], maxPage: number}>}
         */
        load: async (keyword, options, page) => {

        },

        /**
         * 用下一页标记加载搜索结果。
         * 实现了 `load` 函数时，此字段会被忽略。
         * @param keyword {string}
         * @param options {(string)[]} - 来自 optionList 的选项
         * @param next {string | null} - 下一页标记，第一页为 null
         * @returns {Promise<{comics: Comic[], next: string?}>} - 没有下一页时 next 为 null
         */
        loadNext: async (keyword, options, next) => {

        },

        // 提供搜索选项
        optionList: [
            {
                // [可选] 默认为 `select`
                // 类型：select、multi-select、dropdown
                // select 只有一个选中值
                // multi-select 可以有多个选中值或没有。`load` 函数会收到由选中值数组组成的 JSON 字符串
                // dropdown 只有一个选中值。没有默认值时选中第一项
                type: "select",
                // 单个选项用 `-` 分隔值和文字，左边是值，右边是文字
                options: [
                    "0-time",
                    "1-popular"
                ],
                // 选项标签
                label: "sort",
                // 默认选中的选项
                default: null,
            }
        ],

        // 启用标签建议
        enableTagsSuggestions: false,
        // [可选] 处理标签建议的点击
        onTagSuggestionSelected: (namespace, tag) => {
            // 返回要插入搜索框的文字
            return `${namespace}:${tag}`
        },
    }
```

这一部分用于加载搜索结果。

`load` 和 `loadNext` 函数用于加载搜索结果。

实现了 `load` 函数时，`loadNext` 函数会被忽略。

#### 收藏

```javascript
    // 收藏相关
    favorites = {
        // 是否支持多个收藏夹
        // 为 false 时不需要 loadFolders、addFolder 和 deleteFolder
        multiFolder: false,
        // [可选] 网站按从旧到新排列收藏时设为 true，影响拉取网络收藏到本地时的顺序
        isOldToNewSort: false,
        // [可选] 一本漫画只能放在一个收藏夹时设为 true
        singleFolderForSingleComic: false,
        /**
         * 添加或删除收藏。
         * 抛出 `Login expired` 表示登录过期，应用会自动重新登录并重新添加/删除收藏
         * @param comicId {string}
         * @param folderId {string}
         * @param isAdding {boolean} - true 为添加，false 为删除
         * @param favoriteId {string?} - [Comic.favoriteId]，仅从网络收藏页操作时提供，App 2.8.6 及更早版本不会传入
         * @returns {Promise<any>} - 返回任意值表示成功
         */
        addOrDelFavorite: async (comicId, folderId, isAdding, favoriteId) => {

        },
        /**
         * 加载收藏夹。
         * 抛出 `Login expired` 表示登录过期，应用会自动重新登录并重试。
         * comicId 不为 null 时，返回包含该漫画的收藏夹。
         * @param comicId {string?}
         * @returns {Promise<{folders: {[p: string]: string}, favorited: string[]}>} - `folders` 是收藏夹 ID 到名称的映射，`favorited` 是包含该漫画的收藏夹 ID 列表
         */
        loadFolders: async (comicId) => {

        },
        /**
         * 添加收藏夹
         * @param name {string}
         * @returns {Promise<any>} - 返回任意值表示成功
         */
        addFolder: async (name) => {

        },
        /**
         * 删除收藏夹
         * @param folderId {string}
         * @returns {Promise<void>} - 返回任意值表示成功
         */
        deleteFolder: async (folderId) => {

        },
        /**
         * 加载收藏夹中的漫画
         * 抛出 `Login expired` 表示登录过期，应用会自动重新登录并重试。
         * @param page {number}
         * @param folder {string?} - 收藏夹 ID，不支持多个收藏夹时为 null
         * @returns {Promise<{comics: Comic[], maxPage: number}>}
         */
        loadComics: async (page, folder) => {

        },
        /**
         * 用下一页标记加载漫画
         * @param next {string | null} - 下一页标记，第一页为 null
         * @param folder {string}
         * @returns {Promise<{comics: Comic[], next: string?}>}
         */
        loadNext: async (next, folder) => {

        },
    }
```

这一部分用于管理漫画源的网络收藏。

`loadComics` 和 `loadNext` 函数用于加载收藏夹中的漫画。实现了 `loadComics` 函数时，`loadNext` 函数会被忽略。

#### 漫画详情

```javascript
    /// 单本漫画相关
    comic = {
        /**
         * 加载漫画信息
         * @param id {string}
         * @returns {Promise<ComicDetails>}
         */
        loadInfo: async (id) => {

        },
        /**
         * [可选] 加载漫画的缩略图
         *
         * 要把图片的一部分用作缩略图，返回 `${url}@x=${start}-${end}&y=${start}-${end}`
         * - 未提供宽度时使用完整宽度
         * - 未提供高度时使用完整高度
         * @param id {string}
         * @param next {string?} - 下一页标记，第一页为 null
         * @returns {Promise<{thumbnails: string[], next: string?}>} - `next` 是下一页标记，没有更多时为 null
         */
        loadThumbnails: async (id, next) => {

        },

        /**
         * 给漫画评分
         * @param id
         * @param rating {number} - [0-10]，应用使用 5 星制，1 分 = 0.5 星
         * @returns {Promise<any>} - 返回任意值表示成功
         */
        starRating: async (id, rating) => {

        },

        /**
         * 加载章节的图片
         * @param comicId {string}
         * @param epId {string?}
         * @returns {Promise<{images: string[]}>}
         */
        loadEp: async (comicId, epId) => {

        },
        /**
         * [可选] 提供图片加载配置
         * @param url
         * @param comicId
         * @param epId
         * @returns {ImageLoadingConfig | Promise<ImageLoadingConfig>}
         */
        onImageLoad: (url, comicId, epId) => {
            return {}
        },
        /**
         * [可选] 提供缩略图加载配置
         * @param url {string}
         * @returns {ImageLoadingConfig | Promise<ImageLoadingConfig>}
         *
         * `ImageLoadingConfig.modifyImage` 和 `ImageLoadingConfig.onLoadFailed` 会被忽略，
         * 缩略图不支持这两项。
         */
        onThumbnailLoad: (url) => {
            return {}
        },
        /**
         * [可选] 点赞或取消点赞漫画
         * @param id {string}
         * @param isLike {boolean} - true 为点赞，false 为取消
         * @returns {Promise<void>}
         */
        likeComic: async (id, isLike) =>  {

        },
        /**
         * [可选] 加载评论
         *
         * 自应用版本 1.0.6 起，评论支持富文本。
         * 支持以下 HTML 标签：['a', 'b', 'i', 'u', 's', 'br', 'span', 'img'].
         * span 标签支持 style 属性，但仅支持 font-weight、font-style、text-decoration。
         * 所有图片都会放在评论末尾。
         * 会自动识别链接，但仅支持 http/https 链接。
         * @param comicId {string}
         * @param subId {string?} - ComicDetails.subId
         * @param page {number}
         * @param replyTo {string?} - 要回复的评论 ID，回复评论时不为 null
         * @returns {Promise<{comments: Comment[], maxPage: number?}>}
         */
        loadComments: async (comicId, subId, page, replyTo) => {

        },
        /**
         * [可选] 发送评论，返回任意值表示成功
         * @param comicId {string}
         * @param subId {string?} - ComicDetails.subId
         * @param content {string}
         * @param replyTo {string?} - 要回复的评论 ID，回复评论时不为 null
         * @returns {Promise<any>}
         */
        sendComment: async (comicId, subId, content, replyTo) => {

        },
        /**
         * [可选] 加载章节评论
         *
         * 章节评论显示在阅读器中。
         * 富文本支持与 loadComments 相同。
         *
         * 说明：控制回复功能的方法：
         * - 评论不支持回复时，把它的 `id` 设为 null/undefined
         * - 或把它的 `replyCount` 设为 null/undefined
         * - 只有 `id` 和 `replyCount` 都存在时才显示回复按钮
         *
         * @param comicId {string}
         * @param epId {string} - 章节 ID
         * @param page {number}
         * @param replyTo {string?} - 要回复的评论 ID，回复评论时不为 null
         * @returns {Promise<{comments: Comment[], maxPage: number?}>}
         *
         * @example
         * // 不支持回复的评论示例：
         * return {
         *   comments: data.list.map(e => ({
         *     userName: e.user_name,
         *     avatar: e.user_avatar,
         *     content: e.comment,
         *     time: e.create_at,
         *     replyCount: null,  // 或 undefined - 不支持回复
         *     id: null,          // 或 undefined - 不支持回复
         *   })),
         *   maxPage: Math.ceil(total / 20)
         * }
         */
        loadChapterComments: async (comicId, epId, page, replyTo) => {

        },
        /**
         * [可选] 发送章节评论，返回任意值表示成功
         * @param comicId {string}
         * @param epId {string} - 章节 ID
         * @param content {string}
         * @param replyTo {string?} - 要回复的评论 ID，回复评论时不为 null
         * @returns {Promise<any>}
         */
        sendChapterComment: async (comicId, epId, content, replyTo) => {

        },
        /**
         * [可选] 点赞或取消点赞评论
         * @param comicId {string}
         * @param subId {string?} - ComicDetails.subId
         * @param commentId {string}
         * @param isLike {boolean} - true 为点赞，false 为取消
         * @returns {Promise<number | void>} - 新的点赞数，可以不返回
         */
        likeComment: async (comicId, subId, commentId, isLike) => {

        },
        /**
         * [可选] 给评论投票
         * @param id {string} - comicId
         * @param subId {string?} - ComicDetails.subId
         * @param commentId {string} - commentId
         * @param isUp {boolean} - true 为赞成，false 为反对
         * @param isCancel {boolean} - true 为取消，false 为投票
         * @returns {Promise<number>} - 新的分数
         */
        voteComment: async (id, subId, commentId, isUp, isCancel) => {

        },
        // {string?} - 正则表达式字符串，用于从用户输入中识别漫画 ID
        idMatch: null,
        /**
         * [可选] 处理标签点击事件
         * @param namespace {string}
         * @param tag {string}
         * @returns {PageJumpTarget} - 见“跳转目标”
         */
        onClickTag: (namespace, tag) => {

        },
        /**
         * [可选] 处理链接
         */
        link: {
            /**
             * 设置接受的域名
             */
            domains: [
                'example.com'
            ],
            /**
             * 把 URL 解析为漫画 ID
             * @param url {string}
             * @returns {string | null}
             */
            linkToId: (url) => {

            }
        },
        // 启用标签翻译
        enableTagsTranslate: false,
        /**
         * [可选] 从网站下载压缩包，提供后详情页的下载选项会显示压缩包列表
         */
        archive: {
            /**
             * 获取可下载的压缩包
             * @param comicId {string}
             * @returns {Promise<{title: string, description: string, id: string}[]>}
             */
            getArchives: async (comicId) => {

            },
            /**
             * 获取压缩包的下载地址
             * @param comicId {string}
             * @param archiveId {string} - getArchives 返回的 id
             * @returns {Promise<string>}
             */
            getDownloadUrl: async (comicId, archiveId) => {

            }
        },
    }

```

这一部分用于加载漫画详情。

#### 设置

```javascript
    /*
    [可选] 设置相关
    用 this.loadSetting 读取设置
    ```
    let setting1Value = this.loadSetting('setting1')
    console.log(setting1Value)
    ```
     */
    settings = {
        setting1: {
            // 标题
            title: "Setting1",
            // 类型：input、select、switch、callback
            type: "select",
            // 选项
            options: [
                {
                    // 值
                    value: 'o1',
                    // [可选] 文字，未设置时用 value 作文字
                    text: 'Option 1',
                },
            ],
            default: 'o1',
        },
        setting2: {
            title: "Setting2",
            type: "switch",
            default: true,
        },
        setting3: {
            title: "Setting3",
            type: "input",
            validator: null, // string | null，正则表达式字符串
            default: '',
        },
        setting4: {
            title: "Setting4",
            type: "callback",
            buttonText: "Click me",
            /**
             * 回调函数
             *
             * 回调函数返回 Promise 时，按钮会显示加载状态，直到 Promise 完成。
             * @returns {void | Promise<any>}
             */
            callback: () => {
                // 执行操作
            }
        }
    }
```

这一部分用于提供漫画源的设置项。选项需要随运行状态变化时，可以把 `settings` 写成 getter：`get settings() { return {...} }`。

#### 翻译

```javascript
    // [可选] 本配置中字符串的翻译
    translation = {
        'zh_CN': {
            'Setting1': '设置1',
            'Setting2': '设置2',
            'Setting3': '设置3',
        },
        'zh_TW': {},
        'en': {}
    }
```

这一部分用于提供漫画源的翻译。

> 说明：UI API 中的字符串不会自动翻译，需要用 `this.translate(key)` 翻译。它只查找与当前语言完全一致的键，例如 `en_US`。
