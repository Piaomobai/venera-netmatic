// Local integration fixture for tool/headless_account_smoke.py. It keeps its
// "website" state in the source data file and never touches the network.
class AccountFixture extends ComicSource {
    name = 'Account Fixture';
    key = 'account_fixture';
    version = '1.0.0';
    minAppVersion = '1.0.0';
    url = 'http://127.0.0.1:9/source.js';

    state() {
        return this.loadData('state') || {
            folders: {f1: 'Reading', f2: 'Later'},
            favorites: {f1: [], f2: []},
            comments: [{id: 'm1', userName: 'other', content: 'first', replyCount: 1, score: 2}],
            replies: {m1: [{id: 'm2', userName: 'other', content: 'a reply'}]},
            chapter: [{id: 'k1', userName: 'other', content: 'chapter talk', score: 0}],
            liked: false,
            rating: 0,
            sends: 0,
        };
    }

    store(state) {
        this.saveData('state', state);
    }

    account = {
        login: async (username, password) => {
            if (password !== 'fixture-password') throw 'Wrong password';
            this.saveData('token', 'fixture');
        },
        logout: () => this.deleteData('token'),
    };

    requireToken() {
        if (!this.loadData('token')) throw 'Login expired';
    }

    favorites = {
        multiFolder: true,
        loadFolders: async (comicId) => {
            this.requireToken();
            const state = this.state();
            return {
                folders: state.folders,
                favorited: comicId ? Object.keys(state.favorites).filter(f => state.favorites[f].includes(comicId)) : [],
            };
        },
        loadComics: async (page, folder) => {
            this.requireToken();
            const state = this.state();
            return {
                comics: (state.favorites[folder] || []).map(id => new Comic({id: id, title: 'Comic ' + id, cover: ''})),
                maxPage: 1,
            };
        },
        addOrDelFavorite: async (comicId, folderId, isAdding) => {
            this.requireToken();
            const state = this.state();
            const list = state.favorites[folderId];
            if (!list) throw 'Folder not found';
            // A toggle, like some real sites: the direction is ignored.
            const at = list.indexOf(comicId);
            if (at < 0) list.push(comicId); else list.splice(at, 1);
            this.store(state);
        },
        addFolder: async (name) => {
            this.requireToken();
            const state = this.state();
            const id = 'f' + (Object.keys(state.folders).length + 1);
            state.folders[id] = name;
            state.favorites[id] = [];
            this.store(state);
        },
        deleteFolder: async (id) => {
            this.requireToken();
            const state = this.state();
            delete state.folders[id];
            delete state.favorites[id];
            this.store(state);
        },
    };

    comic = {
        loadInfo: async (id) => {
            const state = this.state();
            return new ComicDetails({
                title: 'Comic ' + id,
                cover: '',
                tags: {},
                chapters: {'e1': 'One'},
                subId: 'sub-' + id,
                isLiked: state.liked,
            });
        },
        loadEp: async () => ({images: []}),
        loadComments: async (comicId, subId, page, replyTo) => {
            if (subId !== 'sub-' + comicId) throw 'Wrong subId';
            const state = this.state();
            const list = replyTo ? state.replies[replyTo] || [] : state.comments;
            return {comments: list.map(c => new Comment(c)), maxPage: 1};
        },
        sendComment: async (comicId, subId, content, replyTo) => {
            this.requireToken();
            if (subId !== 'sub-' + comicId) throw 'Wrong subId';
            const state = this.state();
            state.sends += 1;
            const comment = {id: 's' + state.sends, userName: 'me', content: content};
            if (replyTo) {
                (state.replies[replyTo] = state.replies[replyTo] || []).push(comment);
            } else {
                state.comments.push(comment);
            }
            this.store(state);
            // The site applied it, then the connection dropped.
            if (content === 'drop') throw 'Connection reset by peer';
        },
        loadChapterComments: async (comicId, epId, page, replyTo) => {
            return {comments: this.state().chapter.map(c => new Comment(c)), maxPage: 1};
        },
        sendChapterComment: async (comicId, epId, content, replyTo) => {
            this.requireToken();
            const state = this.state();
            state.sends += 1;
            state.chapter.push({id: 's' + state.sends, userName: 'me', content: content});
            this.store(state);
        },
        likeComment: async (comicId, subId, commentId, isLike) => {
            this.requireToken();
            return isLike ? 3 : 2;
        },
        voteComment: async (comicId, subId, commentId, isUp, isCancel) => {
            this.requireToken();
            return isCancel ? 2 : isUp ? 3 : 1;
        },
        likeComic: async (id, isLike) => {
            this.requireToken();
            const state = this.state();
            state.liked = isLike;
            this.store(state);
        },
        starRating: async (id, rating) => {
            this.requireToken();
            const state = this.state();
            state.rating = rating;
            this.store(state);
        },
    };
}
