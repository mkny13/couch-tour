import Foundation

/// Parsed event posted from the YouTube IFrame Player API JS bridge (`WKScriptMessageHandler`).
public struct YouTubePlayerEvent: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case ready
        case stateChange
        case timeUpdate
        case error
    }

    public let kind: Kind
    /// `YT.PlayerState`: -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued.
    public let state: Int?
    /// YouTube IFrame error code (2, 5, 100, 101, 150).
    public let errorCode: Int?
    public let videoId: String?
    public let title: String?
    public let playlistIndex: Int
    public let currentTimeSeconds: Double
    public let durationSeconds: Double

    public init(
        kind: Kind,
        state: Int? = nil,
        errorCode: Int? = nil,
        videoId: String? = nil,
        title: String? = nil,
        playlistIndex: Int = 0,
        currentTimeSeconds: Double = 0,
        durationSeconds: Double = 0
    ) {
        self.kind = kind
        self.state = state
        self.errorCode = errorCode
        self.videoId = videoId
        self.title = title
        self.playlistIndex = playlistIndex
        self.currentTimeSeconds = currentTimeSeconds
        self.durationSeconds = durationSeconds
    }
}

public struct YouTubeProgressUpdate: Equatable, Sendable {
    public let queueKey: String
    public let trackIndex: Int
    public let positionMs: Int64
    public let title: String

    public init(queueKey: String, trackIndex: Int, positionMs: Int64, title: String) {
        self.queueKey = queueKey
        self.trackIndex = trackIndex
        self.positionMs = positionMs
        self.title = title
    }
}

/// Pure helpers for the macOS YouTube IFrame Player API embed (#1108, D256, D388).
public enum YouTubeEmbed {
    public static let scriptMessageName = "couchTourYouTube"

    public static func embedVideoId(for ref: YouTubeRef) -> String? {
        switch ref {
        case .video(let videoId):
            return videoId
        case .playlist(_, let startVideoId):
            return startVideoId
        case .channel:
            return nil
        }
    }

    public static func embedPlayerVars(
        for ref: YouTubeRef,
        startIndex: Int = 0,
        startSeconds: Double = 0,
        autoplay: Bool = true
    ) -> [String: AnyHashable] {
        var vars: [String: AnyHashable] = [
            "autoplay": autoplay ? 1 : 0,
            "playsinline": 1,
            "enablejsapi": 1,
        ]
        let clampedStart = Int(max(0, startSeconds))
        switch ref {
        case .video:
            if clampedStart > 0 {
                vars["start"] = clampedStart
            }
        case .playlist(let listId, let startVideoId):
            vars["listType"] = "playlist"
            vars["list"] = listId
            // When `watch?v=&list=` supplies a startVideoId, let the player resolve the
            // matching index rather than overriding it with `index`.
            if startVideoId == nil {
                vars["index"] = max(0, startIndex)
            }
            if clampedStart > 0 {
                vars["start"] = clampedStart
            }
        case .channel:
            break
        }
        return vars
    }

    public static func embedHTML(
        for ref: YouTubeRef,
        startIndex: Int = 0,
        startSeconds: Double = 0,
        autoplay: Bool = true
    ) -> String {
        let videoId = embedVideoId(for: ref)
        let playerVars = embedPlayerVars(
            for: ref,
            startIndex: startIndex,
            startSeconds: startSeconds,
            autoplay: autoplay
        )
        let varsJSON: String
        if let data = try? JSONSerialization.data(withJSONObject: playerVars, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            varsJSON = str
        } else {
            varsJSON = "{}"
        }
        let videoIdJS: String
        if let videoId,
           let data = try? JSONSerialization.data(withJSONObject: [videoId]),
           let arr = String(data: data, encoding: .utf8),
           arr.count >= 2 {
            // Unwrap the single-element JSON array to get a safely escaped JS string literal.
            videoIdJS = String(arr.dropFirst().dropLast())
        } else {
            videoIdJS = "undefined"
        }

        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
          html, body, #player {
            margin: 0;
            padding: 0;
            width: 100%;
            height: 100%;
            background: #000;
            overflow: hidden;
          }
        </style>
        </head>
        <body>
        <div id="player"></div>
        <script>
          var player = null;
          var tickTimer = null;

          function snapshot() {
            var data = (player && typeof player.getVideoData === 'function') ? (player.getVideoData() || {}) : {};
            var idx = (player && typeof player.getPlaylistIndex === 'function') ? player.getPlaylistIndex() : 0;
            var t = (player && typeof player.getCurrentTime === 'function') ? player.getCurrentTime() : 0;
            var dur = (player && typeof player.getDuration === 'function') ? player.getDuration() : 0;
            return {
              videoId: typeof data.video_id === 'string' ? data.video_id : '',
              title: typeof data.title === 'string' ? data.title : '',
              playlistIndex: (typeof idx === 'number' && isFinite(idx) && idx >= 0) ? Math.floor(idx) : 0,
              currentTime: (typeof t === 'number' && isFinite(t) && t >= 0) ? t : 0,
              duration: (typeof dur === 'number' && isFinite(dur) && dur >= 0) ? dur : 0
            };
          }

          function post(payload) {
            try {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(scriptMessageName)) {
                window.webkit.messageHandlers.\(scriptMessageName).postMessage(payload);
              }
            } catch (e) {}
          }

          function startTicker() {
            stopTicker();
            tickTimer = setInterval(function() {
              if (player && typeof player.getPlayerState === 'function' && player.getPlayerState() === 1) {
                var msg = snapshot();
                msg.type = 'timeUpdate';
                msg.state = 1;
                post(msg);
              }
            }, 1000);
          }

          function stopTicker() {
            if (tickTimer !== null) {
              clearInterval(tickTimer);
              tickTimer = null;
            }
          }

          function onYouTubeIframeAPIReady() {
            var config = {
              width: '100%',
              height: '100%',
              playerVars: \(varsJSON),
              events: {
                onReady: function() {
                  var msg = snapshot();
                  msg.type = 'ready';
                  post(msg);
                },
                onStateChange: function(event) {
                  var msg = snapshot();
                  msg.type = 'stateChange';
                  msg.state = event && typeof event.data === 'number' ? event.data : -1;
                  if (msg.state === 1) { startTicker(); } else { stopTicker(); }
                  post(msg);
                },
                onError: function(event) {
                  stopTicker();
                  var msg = snapshot();
                  msg.type = 'error';
                  msg.errorCode = event && typeof event.data === 'number' ? event.data : -1;
                  post(msg);
                }
              }
            };
            var vid = \(videoIdJS);
            if (vid) { config.videoId = vid; }
            player = new YT.Player('player', config);
          }

          window.couchTourPlay = function() { if (player && player.playVideo) player.playVideo(); };
          window.couchTourPause = function() { if (player && player.pauseVideo) player.pauseVideo(); };
          window.couchTourNext = function() { if (player && player.nextVideo) player.nextVideo(); };
          window.couchTourPrevious = function() { if (player && player.previousVideo) player.previousVideo(); };
          window.couchTourSeek = function(sec) { if (player && player.seekTo) player.seekTo(sec, true); };
          window.couchTourSetVolume = function(vol) { if (player && player.setVolume) player.setVolume(vol); };
        </script>
        <script src="https://www.youtube.com/iframe_api"></script>
        </body>
        </html>
        """
    }

    public static func parseEvent(_ body: [String: Any]) -> YouTubePlayerEvent? {
        guard let rawType = body["type"] as? String,
              let kind = YouTubePlayerEvent.Kind(rawValue: rawType) else { return nil }
        let state = (body["state"] as? NSNumber)?.intValue
        let errorCode = (body["errorCode"] as? NSNumber)?.intValue
        let videoId = (body["videoId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let title = (body["title"] as? String).flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let playlistIndex = max(0, (body["playlistIndex"] as? NSNumber)?.intValue ?? 0)
        let currentTime = max(0, (body["currentTime"] as? NSNumber)?.doubleValue ?? 0)
        let duration = max(0, (body["duration"] as? NSNumber)?.doubleValue ?? 0)
        return YouTubePlayerEvent(
            kind: kind,
            state: state,
            errorCode: errorCode,
            videoId: videoId,
            title: title,
            playlistIndex: playlistIndex,
            currentTimeSeconds: currentTime,
            durationSeconds: duration
        )
    }

    public static func youtubeProgressUpdate(for ref: YouTubeRef, event: YouTubePlayerEvent) -> YouTubeProgressUpdate? {
        let nonEmpty: (String?) -> String? = { raw in
            guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        let positionMs = max(0, Int64((event.currentTimeSeconds * 1000).rounded()))
        switch ref {
        case .video(let videoId):
            let title = nonEmpty(event.title) ?? nonEmpty(event.videoId) ?? videoId
            return YouTubeProgressUpdate(
                queueKey: youtubeQueueKey(videoId),
                trackIndex: 0,
                positionMs: positionMs,
                title: title
            )
        case .playlist(let listId, _):
            let title = nonEmpty(event.title) ?? nonEmpty(event.videoId) ?? listId
            return YouTubeProgressUpdate(
                queueKey: ytlistQueueKey(listId),
                trackIndex: max(0, event.playlistIndex),
                positionMs: positionMs,
                title: title
            )
        case .channel:
            return nil
        }
    }

    public static func shouldSkipOnError(_ code: Int, isPlaylist: Bool) -> Bool {
        isPlaylist && (code == 101 || code == 150)
    }

    public static func errorMessage(for code: Int) -> String {
        switch code {
        case 2:
            return "Invalid YouTube video or playlist ID."
        case 5:
            return "This video couldn't be played in the embedded player."
        case 100:
            return "This video was not found or is private."
        case 101, 150:
            return "The owner has disabled embedded playback for this video."
        default:
            return "YouTube playback failed (error \(code))."
        }
    }

    public static func thumbnailURL(for videoId: String) -> String {
        "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
    }

    /// Once a `watch?v=&list=` session starts playing or advances, the player has resolved the
    /// playlist index, so subsequent surface reloads (e.g. switching between rail and expanded
    /// Now Playing) must resume by `index` rather than restarting at `startVideoId`.
    public static func resolvedPlaylistRef(
        for ref: YouTubeRef,
        event: YouTubePlayerEvent
    ) -> YouTubeRef {
        guard case .playlist(let listId, let startVideoId?) = ref else { return ref }
        let isLivePlayback = event.kind == .timeUpdate
            || (event.kind == .stateChange && (event.state == 1 || event.state == 2))
            || (event.videoId != nil && event.videoId != startVideoId)
        return isLivePlayback ? .playlist(listId, startVideoId: nil) : ref
    }
}
