# Entity links audit (#905 / #910)

Every place a show date, artist or venue is rendered as `Text`, and whether it is a link
(`EntityLink` in `EntityLink.kt`). "Before" is the state at `eaca7f2`.

## Android

| surface | file:line | entity | linked before | linked after | reason if not linked |
|---|---|---|---|---|---|
| Home In Progress row | `HomeScreen.kt:~721` | artist | no (row opens the queue) | yes `home.inprogress.link.artist` | Playlist / YouTube / archive queues have no artist screen, so the name stays plain text there |
| Home In Progress row | `HomeScreen.kt:~745` | date | no | yes `home.inprogress.link.date` (opens the show) | Only for show/recording queues; playlist rows show a title, not a date |
| Home In Progress row | `HomeScreen.kt:~764` | venue | not shown | yes `home.inprogress.link.venue` | Added as a second line from `Progress.subtitle`, show/recording queues only |
| Home Next Tour Stop card | `HomeScreen.kt:~538` | artist | row-level tap only | yes `home.nextstop.link.artist` | |
| Home Next Tour Stop card | `HomeScreen.kt:~548` | date | row-level tap only | yes `home.nextstop.link.date` | |
| Home Next Tour Stop card | `HomeScreen.kt:~559` | venue | no | yes `home.nextstop.link.venue` | |
| Home Next Tour Stop card | `HomeScreen.kt:~559` | tour | no | no | Tour name has no destination on Android that scopes to one tour from a card; stays in the subtitle |
| Home Discover rows | `HomeScreen.kt:~879` | date, artist, venue | row-level tap only | yes `home.discover.link.{date,artist,venue}` | |
| Home Favorites / Surprise me | `HomeScreen.kt` | artist | artist rows already navigate | unchanged | The row itself is the artist link |
| Mini player | `MainActivity.kt:~904` | date, artist | no (row opens the player) | yes `miniplayer.link.{date,artist}` | Venue is not rendered in the bar (one-line layout) |
| Now Playing header | `NowPlaying.kt:~278` | artist | whole row opened the show | yes `nowplaying.link.artist` | |
| Now Playing header | `NowPlaying.kt:~291` | date | whole row opened the show | yes `nowplaying.link.date` | |
| Now Playing header | `NowPlaying.kt:~305` | venue | no | yes `nowplaying.link.venue` | |
| Show detail header | `ShowScreens.kt:~279` | artist | no | yes `show.link.artist` | |
| Show detail header | `ShowScreens.kt:~300` | venue | no | yes `show.link.venue` | |
| Show detail header | `ShowScreens.kt:~290` | date | no | no | It is the page the user is already on |
| History | `LibraryScreens.kt:462` | date, artist, venue | row-level tap | no | Rows are the shared string-based `RowItem`; needs structured link params. Follow-up |
| Library: My Shows | `LibraryScreens.kt:~393` | date, venue | row-level tap | no | Same shared `RowItem`. Follow-up |
| Library: My Tracks | `LibraryScreen.kt` | date, artist | row-level tap | no | Same shared `RowItem`. Follow-up |
| Library: playlists, local playlists | `LibraryScreens.kt:88`, `LocalPlaylist.kt` | artist, date on track rows | row-level tap | no | Track rows are string subtitles; follow-up |
| Search results | `SearchScreen.kt`, `MainActivity.kt:~652-669` | artist, date | hit-level tap | no | Rows already open the artist/show they name (the row is the link); venue not shown |
| Artist / period show lists | `CatalogScreens.kt:127,632` | date, venue | row-level tap | no | The row is the show link; venue sits in the shared `RowItem` subtitle. Follow-up |
| Tour picker | `CatalogScreens.kt:792` | tour | already selects the tour | unchanged | |
| Google TV (`TvBrowse.kt`, `TvNowPlaying.kt`) | | all | no | no | D-pad focus-driven; inline links inside focusable cards would break focus traversal |

Follow-up: give `RowItem` structured date/artist/venue slots so the "no" rows above can adopt `EntityLink`.
