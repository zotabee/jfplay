// ==UserScript==
// @name         jfplay
// @namespace    https://github.com/zotabee/jfplay
// @version      1.1
// @description  Play movies and episodes from the Jellyfin web UI in a desktop player (MPC-HC, mpv.net, mpc-qt) through jfplay.exe.
// @author       zotabee
// @license      MIT
// @homepageURL  https://github.com/zotabee/jfplay
// @supportURL   https://github.com/zotabee/jfplay/issues
// @downloadURL  https://raw.githubusercontent.com/zotabee/jfplay/main/jfplay.user.js
// @updateURL    https://raw.githubusercontent.com/zotabee/jfplay/main/jfplay.user.js
// @match        http://localhost:8096/web/*
// @match        http://127.0.0.1:8096/web/*
// @run-at       document-start
// @inject-into  page
// @grant        none
// ==/UserScript==

/*
 * How it works
 *
 * 1. The Jellyfin web client loads its player plugins from the "plugins" list in config.json.
 *    This script adds one name to that list and defines that plugin on window.
 * 2. The plugin is a video player with a higher priority than the browser's own player, so every
 *    Play goes to it: Play, Resume, Next Up, Play all, episode lists, the ... menu. Jellyfin still
 *    picks the episode, the version and the resume point.
 * 3. When Jellyfin hands it a video, the plugin stops itself at once and opens
 *    jfplay:v1/<start in ms>/<UTF-8 file path as hex>. jfplay.exe then starts the player chosen
 *    in jfplay.ini.
 * 4. The web client's "playing" / "stopped" reports for these launches are dropped, so the server
 *    sees nothing: no play count, no resume point change, nothing for scrobbling plugins.
 *
 * Trailers, theme videos, music and live TV channels stay in the browser.
 * To play in the browser again, turn this script off in Violentmonkey and reload the page.
 */
(function () {
  'use strict';

  const PLUGIN = 'jfplayPlayer'; // name added to config.json "plugins"; must not clash with Jellyfin's own
  const SESSION_PREFIX = 'jfplay-'; // PlaySessionId of our launches; reports carrying it are dropped
  const TYPES = new Set(['Movie', 'Episode', 'Video', 'MusicVideo']);
  const REPORTS = ['reportPlaybackStart', 'reportPlaybackProgress', 'reportPlaybackStopped'];
  const FINISH_FALLBACK_MS = 3000;
  const REPEAT_MS = 3000; // the same link again within this time is a double click: ignored

  // jfplay opens the file itself; the server never streams or transcodes anything for it.
  // The transcoding profile is a placeholder whose URL is never requested. Without it, when the server
  // refuses direct play of an item's main version (a PGS/ASS subtitle selected, a DVD/Blu-ray folder,
  // ...), the web client would switch to another version of a multi-version movie.
  const DEVICE_PROFILE = {
    Name: 'jfplay',
    MaxStreamingBitrate: 1000000000,
    MaxStaticBitrate: 1000000000,
    DirectPlayProfiles: [{ Type: 'Video' }, { Type: 'Audio' }],
    TranscodingProfiles: [
      { Type: 'Video', Context: 'Streaming', Protocol: 'hls', Container: 'ts', VideoCodec: 'h264', AudioCodec: 'aac' },
    ],
    ContainerProfiles: [],
    CodecProfiles: [],
    SubtitleProfiles: [{ Method: 'Embed' }, { Method: 'External' }],
  };

  let lastLink = '';
  let lastLinkAt = 0;

  if (window[PLUGIN]) return; // already injected

  const log = (...args) => console.info('[jfplay]', ...args);

  // 1. Add the plugin to config.json. The web client loads it with XMLHttpRequest and reads responseText.
  const xhrOpen = XMLHttpRequest.prototype.open;
  const responseTextGetter = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'responseText').get;
  XMLHttpRequest.prototype.open = function (method, url) {
    try {
      if (/(^|\/)config\.json([?#]|$)/.test(String(url))) {
        Object.defineProperty(this, 'responseText', {
          configurable: true,
          get() { return addPlugin(responseTextGetter.call(this)); },
        });
      }
    } catch (e) {
      log('could not watch config.json', e);
    }
    return xhrOpen.apply(this, arguments);
  };

  function addPlugin(text) {
    try {
      const config = JSON.parse(text);
      if (Array.isArray(config.plugins) && !config.plugins.includes(PLUGIN)) {
        config.plugins.push(PLUGIN);
        return JSON.stringify(config);
      }
    } catch (e) {
      // not JSON (yet): leave it alone
    }
    return text;
  }

  // 2. Drop the web client's playback reports for our launches.
  function muteOwnReports(apiClient) {
    if (!apiClient) return;
    for (const name of REPORTS) {
      let proto = Object.getPrototypeOf(apiClient);
      while (proto && !Object.prototype.hasOwnProperty.call(proto, name)) proto = Object.getPrototypeOf(proto);
      if (!proto || typeof proto[name] !== 'function' || proto[name].jfplay) continue;
      const original = proto[name];
      const wrapped = function (info) {
        if (info && String(info.PlaySessionId || '').startsWith(SESSION_PREFIX)) return Promise.resolve();
        return original.apply(this, arguments);
      };
      wrapped.jfplay = true;
      proto[name] = wrapped;
    }
  }

  function jfplayLink(path, startMs) {
    const hex = Array.from(new TextEncoder().encode(path), (b) => b.toString(16).padStart(2, '0')).join('');
    return `jfplay:v1/${Math.max(0, Math.floor(startMs) || 0)}/${hex}`;
  }

  // 3. The player plugin. playbackManager stores its own state on the player object
  //    (streamInfo, audioStreamIndex, _progressInterval, currentState, ...), so ours is prefixed _jf.
  class JfplayPlayer {
    constructor({ events, playbackManager, toast, ServerConnections }) {
      this.name = 'jfplay';
      this.type = 'mediaplayer';
      this.id = 'jfplay';
      this.priority = -10; // the browser video player is 1; the lowest number wins
      this.isLocalPlayer = true;
      this.isExternalPlayer = true;

      this._jfEvents = events;
      this._jfManager = playbackManager;
      this._jfToast = toast;
      this._jfConnections = ServerConnections;
      this._jfSrc = null; // set only between play() and stop()
      this._jfTimeMs = 0;
      this._jfSession = SESSION_PREFIX + '0';
      this._jfLaunch = null;
      this._jfFallback = 0;

      // playbackManager fires 'playbackstart' on the player after it has handled the start
      // (and after the report we drop). Stop right after that, then open the link.
      events.on(this, 'playbackstart', () => setTimeout(() => this._jfFinish(), 0));
      muteOwnReports(window.ApiClient);
      log('player registered');
    }

    canPlayMediaType(mediaType) {
      return String(mediaType || '').toLowerCase() === 'video';
    }

    // Theme videos are played with fullscreen: false; they stay in the browser.
    canPlayItem(item, playOptions) {
      return !!item && TYPES.has(item.Type) && !(playOptions && playOptions.fullscreen === false);
    }

    getDeviceProfile() {
      return Promise.resolve(DEVICE_PROFILE);
    }

    play(options) {
      const item = options.item || {};
      const source = options.mediaSource || {};
      try {
        muteOwnReports(this._jfConnections && this._jfConnections.getApiClient(item.ServerId));
      } catch (e) {
        muteOwnReports(window.ApiClient);
      }
      this._jfSession = SESSION_PREFIX + Date.now().toString(36);
      this._jfTimeMs = Math.floor((options.playerStartPositionTicks || 0) / 10000);
      this._jfSrc = options.url || 'jfplay:';
      this._jfLaunch = {
        path: source.Protocol === 'File' && source.Path ? source.Path : null,
        startMs: this._jfTimeMs,
      };
      clearTimeout(this._jfFallback);
      this._jfFallback = setTimeout(() => this._jfFinish(), FINISH_FALLBACK_MS);
      return Promise.resolve();
    }

    _jfFinish() {
      clearTimeout(this._jfFallback);
      const launch = this._jfLaunch;
      this._jfLaunch = null;
      if (!launch) return;
      // playbackManager.stop() also turns off "play the next episode", so stopping cannot start a chain.
      Promise.resolve()
        .then(() => this._jfManager.stop(this))
        .catch((e) => log('stop failed', e))
        .then(() => {
          if (!launch.path) {
            this._jfNotify('jfplay: this video is not a file on disk, so it cannot be opened in a desktop player.');
            return;
          }
          const link = jfplayLink(launch.path, launch.startMs);
          const now = Date.now();
          if (link === lastLink && now - lastLinkAt < REPEAT_MS) {
            log('ignoring a repeated Play of', launch.path);
            return;
          }
          lastLink = link;
          lastLinkAt = now;
          log('opening', launch.path, 'at', launch.startMs, 'ms');
          window.location.href = link;
        });
    }

    _jfNotify(text) {
      log(text);
      try {
        const toast = typeof this._jfToast === 'function' ? this._jfToast : this._jfToast && this._jfToast.default;
        if (typeof toast === 'function') toast(text);
      } catch (e) {
        // the console line above is enough
      }
    }

    // A Stop that comes before _jfFinish (a phone Stop right after Play, or a new Play that replaces
    // this one) cancels the launch. _jfFinish takes the launch before it stops, so its own stop still opens it.
    stop() {
      if (this._jfLaunch) log('stopped before the launch: nothing opened');
      clearTimeout(this._jfFallback);
      this._jfLaunch = null;
      const src = this._jfSrc;
      this._jfSrc = null;
      if (src) this._jfEvents.trigger(this, 'stopped', [{ src }]);
      return Promise.resolve();
    }

    destroy() {
      this._jfSrc = null;
    }

    currentSrc() {
      return this._jfSrc;
    }

    currentTime(ms) {
      if (ms != null) this._jfTimeMs = ms;
      return this._jfTimeMs;
    }

    duration() {
      return null;
    }

    paused() {
      return false;
    }

    pause() {}

    unpause() {}

    playPause() {}

    seekable() {
      return false;
    }

    getVolume() {
      return 100;
    }

    setVolume() {}

    // The VolumeUp / VolumeDown remote commands call these on a desktop browser.
    volumeUp() {}

    volumeDown() {}

    isMuted() {
      return false;
    }

    setMute() {}

    playSessionId() {
      return this._jfSession;
    }

    supports() {
      return false;
    }
  }

  // The plugin loader awaits window[name], calls it, and constructs the class it returns.
  window[PLUGIN] = () => JfplayPlayer;
})();
