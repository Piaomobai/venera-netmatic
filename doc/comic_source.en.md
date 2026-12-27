# Comic Source

[简体中文](comic_source.md) | **English**

## Introduction

Venera is a comic reader that can read comics from various sources.

All comic sources are written in javascript.

Venera uses [flutter_qjs](https://github.com/wgh136/flutter_qjs) as js engine which is forked from [ekibun](https://github.com/ekibun/flutter_qjs).

This document will describe how to write a comic source for Venera.

## Comic Source List

Venera can display a list of comic sources in the app.

You can use the following repo url:

```text
https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/index.json
```

The repo is maintained by the Venera team.

> The link is a mirror of the original repo. To contribute your comic source, please visit the [original repo](https://github.com/venera-app/venera-configs)

You should provide a repository url to let the app load the comic source list.
The url should point to a JSON file that contains the list of comic sources.

The JSON file should have the following format:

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

Only one of `url` and `filename` should be provided.
The `description` field is optional.

## Create a Comic Source

### Preparation

- Install Venera Netmatic. Using flutter to run the project is recommended since it's easier to debug.
- An editor that supports javascript.
- Download template and venera javascript api from [here](https://github.com/venera-app/venera-configs).

### Start Writing

The template contains detailed comments and examples. You can refer to it when writing your own comic source.

Here is a brief introduction to the template:

> Note: Javascript api document is [here](js_api.en.md).

#### Write basic information

```javascript
class NewComicSource extends ComicSource {
    // Note: The fields which are marked as [Optional] should be removed if not used

    // name of the source
    name = ""

    // unique id of the source
    key = ""

    version = "1.0.0"

    minAppVersion = "1.0.0"

    // update url
    url = ""
// ...
}
```

In this part, you need to do the following:
- Change the class name to your source name.
- Fill in the name, key, version, minAppVersion, and url fields.

Notes:

- `class Name extends ComicSource` must be on one line without leading spaces, and must be the first line in the file that starts with `class`.
- `key` may only contain letters, digits and underscores, and must not repeat the key of an installed source.
- The app refuses to load the source if `minAppVersion` is higher than the app version.
- An updated script must keep the same `key`, otherwise the update fails.

#### init function

```javascript
    /**
     * [Optional] init function
     */
    init() {

    }
```

The function will be called when the source is initialized. You can do some initialization work here. If a request made while `init` runs cannot connect or is answered with 429 or 5xx, the app calls `init` again the next time the source is used after 5 minutes (scheduled tasks, downloads and Headless commands), so `init` should be safe to run more than once.

Remove this function if not used.

#### Account

```javascript
// [Optional] account related
    account = {
        /**
         * [Optional] login with account and password, return any value to indicate success
         * @param account {string}
         * @param pwd {string}
         * @returns {Promise<any>}
         */
        login: async (account, pwd) => {

        },

        /**
         * [Optional] Validate the currently saved session without logging in.
         * Used by headless login/verify. Return false for an expired session;
         * throw for network/server failures. Do not return account data.
         * @returns {Promise<boolean>}
         */
        validateSession: async () => {

        },

        /**
         * [Optional] login with webview
         */
        loginWithWebview: {
            url: "",
            /**
             * check login status
             * @param url {string} - current url
             * @param title {string} - current title
             * @returns {boolean} - return true if login success
             */
            checkStatus: (url, title) => {

            },
            /**
             * [Optional] Callback when login success
             */
            onLoginSuccess: () => {

            },
        },

        /**
         * [Optional] login with cookies
         * Note: Do not provide this together with `this.account.login`
         */
        loginWithCookies: {
            fields: [
                "ipb_member_id",
                "ipb_pass_hash",
                "igneous",
                "star",
            ],
            /**
             * Validate cookies, return false if cookies are invalid.
             *
             * Use `Network.setCookies` to set cookies before validate.
             * @param values {string[]} - same order as `fields`
             * @returns {Promise<boolean>}
             */
            validate: async (values) => {

            },
        },

        /**
         * logout function, clear account related data
         */
        logout: () => {

        },

        // {string?} - register url
        registerWebsite: null
    }
```

In this part, you can implement login, logout, and register functions.

Remove this part if not used.

Headless login supports password and Cookie methods. Login must throw on failure
(an explicit `false` is also treated as failure in headless). A WebView or other
required UI interaction returns `interaction_required`. Logout may return a
Promise; headless awaits it before clearing the local session. See
[Headless account lifecycle](headless_auth.en.md) for input formats and retry rules.

#### Explore page

```javascript
    // explore page list
    explore = [
        {
            // title of the page.
            // title is used to identify the page, it should be unique
            title: "",

            /// multiPartPage or multiPageComicList or mixed
            type: "multiPartPage",

            /**
             * load function
             * @param page {number | undefined} - page number, 1-based. Not passed for `multiPartPage` type
             * @returns {{}}
             * - for `multiPartPage` type, return {title: string, comics: Comic[], viewMore: PageJumpTarget?}[]
             * - for `multiPageComicList` type, for each page(1-based), return {comics: Comic[], maxPage: number}
             * - for `mixed` type, for each page(1-based), return {data: [], maxPage: number?}, data is an array contains Comic[] or {title: string, comics: Comic[], viewMore: PageJumpTarget?}
             */
            load: async (page) => {

            },

            /**
             * Only use for `multiPageComicList` type.
             * `loadNext` would be ignored if `load` function is implemented.
             * @param next {string | null} - next page token, null if first page
             * @returns {Promise<{comics: Comic[], next: string?}>} - next is null if no next page.
             */
            loadNext(next) {},
        }
    ]
```

In this part, you can implement the explore page.

A comic source can have multiple explore pages.

There are three types of explore pages:
- multiPartPage: An explore page contains multiple parts, each part contains multiple comics.
- multiPageComicList: An explore page contains multiple comics, the comics are loaded page by page.
- mixed: An explore page contains multiple parts, each part can be a list of comics or a block of comics which have a title and a view more button.

See [Jump targets](#jump-targets) for how to write `viewMore`. Without it, the view more button is not shown.

The `singlePageWithMultiPart` type used by older scripts still loads. Its `load` returns `{title: Comic[]}`. Use `multiPartPage` in new scripts.

#### Category Page

```javascript
    // categories
    category = {
        /// title of the category page, used to identify the page, it should be unique
        title: "",
        parts: [
            {
                // title of the part
                name: "Theme",

                // fixed, random or dynamic
                // if random, need to provide `randomNumber` field, which indicates the number of categories to display at the same time
                // if dynamic, provide `loader` instead of `categories`, see below
                type: "fixed",

                // number of categories to display at the same time
                // randomNumber: 5,

                categories: ["All", "Adventure", "School"],

                // category, search or search_with_namespace
                // if `category`, use categoryComics.load to load comics
                // if `search`, use search.load to load comics
                // if `search_with_namespace`, search for `name:category`, such as `Theme:School`
                itemType: "category",

                // [Optional] {string[]?} must have same length as categories, used to provide loading param for each category
                categoryParams: ["all", "adventure", "school"],

                // [Optional] {string} cannot be used with `categoryParams`, set all category params to this value
                groupParam: null,
            }
        ],
        // enable ranking page
        enableRankingPage: false,
    }
```

Category page contains multiple parts, each part contains multiple categories.

A comic source can only have one category page.

`categories` can also be an array of objects, which gives each category its own label and [jump target](#jump-targets). `itemType`, `categoryParams` and `groupParam` are not needed then:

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

Use the `dynamic` type when the categories are generated at runtime. `loader` must synchronously return an array in the same format, not a Promise. If the data comes from the network, fetch and save it in `init`:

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

#### Jump targets

`viewMore`, the `target` of a category and the return value of `onClickTag` all use the same format (PageJumpTarget):

```javascript
// Open search results. options is optional, in the order of search.optionList
{page: "search", attributes: {text: "keyword", options: ["0"]}}

// Open the category comics page. param and options are optional
{page: "category", attributes: {category: "School", param: "school", options: ["newToOld"]}}
```

The older forms still work: the objects `{action: "search", keyword: "keyword"}` and `{action: "category", keyword: "School", param: "school"}`, and the strings `search:keyword`, `category:School` and `category:School@school`. The keyword in a string cannot contain a colon.

#### Category Comics Page

```javascript
    /// category comic loading related
    categoryComics = {
        /**
         * load comics of a category
         * @param category {string} - category name
         * @param param {string?} - category param
         * @param options {string[]} - options from optionList
         * @param page {number} - page number
         * @returns {Promise<{comics: Comic[], maxPage: number}>}
         */
        load: async (category, param, options, page) => {

        },
        // provide options for category comic loading
        optionList: [
            {
                // [Optional] option label
                label: "sort",
                // For a single option, use `-` to separate the value and text, left for value, right for text
                options: [
                    "newToOld-New to Old",
                    "oldToNew-Old to New"
                ],
                // [Optional] {string[]} - hide this option when the category name is in the list
                notShowWhen: null,
                // [Optional] {string[]} - show this option only when the category name is in the list
                showWhen: null
            }
        ],
        /**
         * [Optional] provide options per category, in the same format as optionList.
         * @param category {string}
         * @param param {string?}
         * @returns {Object[] | Promise<Object[]>}
         */
        optionLoader: async (category, param) => {

        },
        // [Optional] ranking page, also set category.enableRankingPage to true
        ranking: {
            // For a single option, use `-` to separate the value and text, left for value, right for text
            options: [
                "day-Day",
                "week-Week"
            ],
            /**
             * load ranking comics
             * @param option {string} - option from the options above
             * @param page {number} - page number
             * @returns {Promise<{comics: Comic[], maxPage: number}>}
             */
            load: async (option, page) => {

            },
            /**
             * load ranking comics with next page token.
             * The field will be ignored if `load` function is implemented.
             * @param option {string}
             * @param next {string | null} - next page token, null for first page
             * @returns {Promise<{comics: Comic[], next: string?}>}
             */
            loadWithNext: async (option, next) => {

            }
        }
    }
```

When user clicks on a category, the category comics page will be displayed.

This part is used to load comics of a category.

#### Search

```javascript
    /// search related
    search = {
        /**
         * load search result
         * @param keyword {string}
         * @param options {(string | null)[]} - options from optionList
         * @param page {number}
         * @returns {Promise<{comics: Comic[], maxPage: number}>}
         */
        load: async (keyword, options, page) => {

        },

        /**
         * load search result with next page token.
         * The field will be ignored if `load` function is implemented.
         * @param keyword {string}
         * @param options {(string)[]} - options from optionList
         * @param next {string | null} - next page token, null for first page
         * @returns {Promise<{comics: Comic[], next: string?}>} - next is null if no next page.
         */
        loadNext: async (keyword, options, next) => {

        },

        // provide options for search
        optionList: [
            {
                // [Optional] default is `select`
                // type: select, multi-select, dropdown
                // For select, there is only one selected value
                // For multi-select, there are multiple selected values or none. The `load` function will receive a json string which is an array of selected values
                // dropdown has one selected value. Without a default, the first option is selected
                type: "select",
                // For a single option, use `-` to separate the value and text, left for value, right for text
                options: [
                    "0-time",
                    "1-popular"
                ],
                // option label
                label: "sort",
                // default selected options
                default: null,
            }
        ],

        // enable tags suggestions
        enableTagsSuggestions: false,
        // [Optional] handle tag suggestion click
        onTagSuggestionSelected: (namespace, tag) => {
            // return the text to insert into search box
            return `${namespace}:${tag}`
        },
    }
```

This part is used to load search results.

`load` and `loadNext` functions are used to load search results.

If `load` function is implemented, `loadNext` function will be ignored.

#### Favorites

```javascript
    // favorite related
    favorites = {
        // whether support multi folders
        // if false, loadFolders, addFolder and deleteFolder are not needed
        multiFolder: false,
        // [Optional] true if the website lists favorites from oldest to newest, used when pulling network favorites to local
        isOldToNewSort: false,
        // [Optional] true if a comic can only be in one folder
        singleFolderForSingleComic: false,
        /**
         * add or delete favorite.
         * throw `Login expired` to indicate login expired, App will automatically re-login and re-add/delete favorite
         * @param comicId {string}
         * @param folderId {string}
         * @param isAdding {boolean} - true for add, false for delete
         * @param favoriteId {string?} - [Comic.favoriteId], only provided from the network favorites page. Not passed by app 2.8.6 and earlier
         * @returns {Promise<any>} - return any value to indicate success
         */
        addOrDelFavorite: async (comicId, folderId, isAdding, favoriteId) => {

        },
        /**
         * load favorite folders.
         * throw `Login expired` to indicate login expired, App will automatically re-login retry.
         * if comicId is not null, return favorite folders which contains the comic.
         * @param comicId {string?}
         * @returns {Promise<{folders: {[p: string]: string}, favorited: string[]}>} - `folders` is a map of folder id to folder name, `favorited` is a list of folder id which contains the comic
         */
        loadFolders: async (comicId) => {

        },
        /**
         * add a folder
         * @param name {string}
         * @returns {Promise<any>} - return any value to indicate success
         */
        addFolder: async (name) => {

        },
        /**
         * delete a folder
         * @param folderId {string}
         * @returns {Promise<void>} - return any value to indicate success
         */
        deleteFolder: async (folderId) => {

        },
        /**
         * load comics in a folder
         * throw `Login expired` to indicate login expired, App will automatically re-login retry.
         * @param page {number}
         * @param folder {string?} - folder id, null for non-multi-folder
         * @returns {Promise<{comics: Comic[], maxPage: number}>}
         */
        loadComics: async (page, folder) => {

        },
        /**
         * load comics with next page token
         * @param next {string | null} - next page token, null for first page
         * @param folder {string}
         * @returns {Promise<{comics: Comic[], next: string?}>}
         */
        loadNext: async (next, folder) => {

        },
    }
```

This part is used to manage network favorites of the source.

`loadComics` and `loadNext` functions are used to load the comics in a folder.
If `loadComics` function is implemented, `loadNext` function will be ignored.

#### Comic Details

```javascript
    /// single comic related
    comic = {
        /**
         * load comic info
         * @param id {string}
         * @returns {Promise<ComicDetails>}
         */
        loadInfo: async (id) => {

        },
        /**
         * [Optional] load thumbnails of a comic
         *
         * To render a part of an image as thumbnail, return `${url}@x=${start}-${end}&y=${start}-${end}`
         * - If width is not provided, use full width
         * - If height is not provided, use full height
         * @param id {string}
         * @param next {string?} - next page token, null for first page
         * @returns {Promise<{thumbnails: string[], next: string?}>} - `next` is next page token, null for no more
         */
        loadThumbnails: async (id, next) => {

        },

        /**
         * rate a comic
         * @param id
         * @param rating {number} - [0-10] app use 5 stars, 1 rating = 0.5 stars,
         * @returns {Promise<any>} - return any value to indicate success
         */
        starRating: async (id, rating) => {

        },

        /**
         * load images of a chapter
         * @param comicId {string}
         * @param epId {string?}
         * @returns {Promise<{images: string[]}>}
         */
        loadEp: async (comicId, epId) => {

        },
        /**
         * [Optional] provide configs for an image loading
         * @param url
         * @param comicId
         * @param epId
         * @returns {ImageLoadingConfig | Promise<ImageLoadingConfig>}
         */
        onImageLoad: (url, comicId, epId) => {
            return {}
        },
        /**
         * [Optional] provide configs for a thumbnail loading
         * @param url {string}
         * @returns {ImageLoadingConfig | Promise<ImageLoadingConfig>}
         *
         * `ImageLoadingConfig.modifyImage` and `ImageLoadingConfig.onLoadFailed` will be ignored.
         * They are not supported for thumbnails.
         */
        onThumbnailLoad: (url) => {
            return {}
        },
        /**
         * [Optional] like or unlike a comic
         * @param id {string}
         * @param isLike {boolean} - true for like, false for unlike
         * @returns {Promise<void>}
         */
        likeComic: async (id, isLike) =>  {

        },
        /**
         * [Optional] load comments
         *
         * Since app version 1.0.6, rich text is supported in comments.
         * Following html tags are supported: ['a', 'b', 'i', 'u', 's', 'br', 'span', 'img'].
         * span tag supports style attribute, but only support font-weight, font-style, text-decoration.
         * All images will be placed at the end of the comment.
         * Auto link detection is enabled, but only http/https links are supported.
         * @param comicId {string}
         * @param subId {string?} - ComicDetails.subId
         * @param page {number}
         * @param replyTo {string?} - commentId to reply, not null when reply to a comment
         * @returns {Promise<{comments: Comment[], maxPage: number?}>}
         */
        loadComments: async (comicId, subId, page, replyTo) => {

        },
        /**
         * [Optional] send a comment, return any value to indicate success
         * @param comicId {string}
         * @param subId {string?} - ComicDetails.subId
         * @param content {string}
         * @param replyTo {string?} - commentId to reply, not null when reply to a comment
         * @returns {Promise<any>}
         */
        sendComment: async (comicId, subId, content, replyTo) => {

        },
        /**
         * [Optional] load chapter comments
         *
         * Chapter comments are displayed in the reader.
         * Same rich text support as loadComments.
         *
         * Note: To control reply functionality:
         * - If a comment does not support replies, set its `id` to null/undefined
         * - Or set its `replyCount` to null/undefined
         * - The reply button will only show when both `id` and `replyCount` are present
         *
         * @param comicId {string}
         * @param epId {string} - chapter id
         * @param page {number}
         * @param replyTo {string?} - commentId to reply, not null when reply to a comment
         * @returns {Promise<{comments: Comment[], maxPage: number?}>}
         *
         * @example
         * // Example for comments without reply support:
         * return {
         *   comments: data.list.map(e => ({
         *     userName: e.user_name,
         *     avatar: e.user_avatar,
         *     content: e.comment,
         *     time: e.create_at,
         *     replyCount: null,  // or undefined - no reply support
         *     id: null,          // or undefined - no reply support
         *   })),
         *   maxPage: Math.ceil(total / 20)
         * }
         */
        loadChapterComments: async (comicId, epId, page, replyTo) => {

        },
        /**
         * [Optional] send a chapter comment, return any value to indicate success
         * @param comicId {string}
         * @param epId {string} - chapter id
         * @param content {string}
         * @param replyTo {string?} - commentId to reply, not null when reply to a comment
         * @returns {Promise<any>}
         */
        sendChapterComment: async (comicId, epId, content, replyTo) => {

        },
        /**
         * [Optional] like or unlike a comment
         * @param comicId {string}
         * @param subId {string?} - ComicDetails.subId
         * @param commentId {string}
         * @param isLike {boolean} - true for like, false for unlike
         * @returns {Promise<number | void>} - new like count, optional
         */
        likeComment: async (comicId, subId, commentId, isLike) => {

        },
        /**
         * [Optional] vote a comment
         * @param id {string} - comicId
         * @param subId {string?} - ComicDetails.subId
         * @param commentId {string} - commentId
         * @param isUp {boolean} - true for up, false for down
         * @param isCancel {boolean} - true for cancel, false for vote
         * @returns {Promise<number>} - new score
         */
        voteComment: async (id, subId, commentId, isUp, isCancel) => {

        },
        // {string?} - regex string, used to identify comic id from user input
        idMatch: null,
        /**
         * [Optional] Handle tag click event
         * @param namespace {string}
         * @param tag {string}
         * @returns {PageJumpTarget} - see "Jump targets"
         */
        onClickTag: (namespace, tag) => {

        },
        /**
         * [Optional] Handle links
         */
        link: {
            /**
             * set accepted domains
             */
            domains: [
                'example.com'
            ],
            /**
             * parse url to comic id
             * @param url {string}
             * @returns {string | null}
             */
            linkToId: (url) => {

            }
        },
        // enable tags translate
        enableTagsTranslate: false,
        /**
         * [Optional] download archives from the website. If provided, the download options on the details page list the archives
         */
        archive: {
            /**
             * get available archives
             * @param comicId {string}
             * @returns {Promise<{title: string, description: string, id: string}[]>}
             */
            getArchives: async (comicId) => {

            },
            /**
             * get the download url of an archive
             * @param comicId {string}
             * @param archiveId {string} - id returned by getArchives
             * @returns {Promise<string>}
             */
            getDownloadUrl: async (comicId, archiveId) => {

            }
        },
    }

```

This part is used to load comic details.

#### Settings

```javascript
    /*
    [Optional] settings related
    Use this.loadSetting to load setting
    ```
    let setting1Value = this.loadSetting('setting1')
    console.log(setting1Value)
    ```
     */
    settings = {
        setting1: {
            // title
            title: "Setting1",
            // type: input, select, switch, callback
            type: "select",
            // options
            options: [
                {
                    // value
                    value: 'o1',
                    // [Optional] text, if not set, use value as text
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
            validator: null, // string | null, regex string
            default: '',
        },
        setting4: {
            title: "Setting4",
            type: "callback",
            buttonText: "Click me",
            /**
             * callback function
             *
             * If the callback function returns a Promise, the button will show a loading indicator until the promise is resolved.
             * @returns {void | Promise<any>}
             */
            callback: () => {
                // do something
            }
        }
    }
```

This part is used to provide settings for the source. If the options change at runtime, write `settings` as a getter: `get settings() { return {...} }`.


#### Translations

```javascript
    // [Optional] translations for the strings in this config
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

This part is used to provide translations for the source.

> Note: strings in the UI api will not be translated automatically. Translate them with `this.translate(key)`, which only looks up the exact current locale, such as `en_US`.
