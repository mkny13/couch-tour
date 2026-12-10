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
| Show detail header | `ShowScreens.kt:~476,948` | tag | no | yes `show.link.tag` | Opens `TagScreen` for phish.in tags; search and show-list tag badges stay D206 filters |
| Show detail track rows | `ShowScreens.kt:~713,1045` | tag | no | yes `show.link.tag` | Opens `TagScreen` for phish.in track tags (#987) |
| History | `LibraryScreens.kt:462` | date, artist, venue | row-level tap | no | Rows are the shared string-based `RowItem`; needs structured link params. Follow-up |
| Library: My Shows | `LibraryScreens.kt:~393` | date, venue | row-level tap | no | Same shared `RowItem`. Follow-up |
| Library: My Tracks | `LibraryScreen.kt` | date, artist | row-level tap | no | Same shared `RowItem`. Follow-up |
| Library: playlists, local playlists | `LibraryScreens.kt:88`, `LocalPlaylist.kt` | artist, date on track rows | row-level tap | no | Track rows are string subtitles; follow-up |
| Search results | `SearchScreen.kt`, `MainActivity.kt:~652-669` | artist, date | hit-level tap | no | Rows already open the artist/show they name (the row is the link); venue not shown |
| Artist / period show lists | `CatalogScreens.kt:127,632` | date, venue | row-level tap | no | The row is the show link; venue sits in the shared `RowItem` subtitle. Follow-up |
| Tour picker | `CatalogScreens.kt:792` | tour | already selects the tour | unchanged | |
| Google TV (`TvBrowse.kt`, `TvNowPlaying.kt`) | | all | no | no | D-pad focus-driven; inline links inside focusable cards would break focus traversal |

Follow-up: give `RowItem` structured date/artist/venue slots so the "no" rows above can adopt `EntityLink`.

## macOS

Every place a show date, artist or venue is rendered as `Text`, and whether it is a link
(`EntityLink` in `macos/CouchTour/DesignSystem/EntityLink.swift`, #909). "Before" is the state at
`5c90545`. Links route through `appModel.navigate(to:)` (`routes(for:)`), so Back walks up through
the artist; the venue destination is `PlayerBarDestination.venue` → `Route.venue`.

| surface | file:line | entity | linked before | linked after | reason if not linked |
|---|---|---|---|---|---|
| Home In Progress card | `HomeView.swift:~290` | artist | no (card menu "Open show" only) | yes `home.inprogress.link.artist` | Playlist / liked-track / external queues name no show, so the artist stays plain text there |
| Home In Progress card | `HomeView.swift:~300` | date | no | yes `home.inprogress.link.date` | Same: show and recording queues only |
| Home In Progress card | `HomeView.swift:~262` | venue | not shown ("Live recording") | yes `home.inprogress.link.venue` | Venue is `Progress.subtitle`; other queue kinds keep "Live recording" |
| Home Next Tour Stop row | `HomeView.swift:~465` | artist | row-level click only | yes `home.nextstop.link.artist` | |
| Home Next Tour Stop row | `HomeView.swift:~471` | date | row-level click only | yes `home.nextstop.link.date` | |
| Home Next Tour Stop row | `HomeView.swift:~477` | venue | no | yes `home.nextstop.link.venue` | |
| Home Next Tour Stop row | `HomeView.swift:~485` | tour | no | no | No tour → artist-period mapping exists in `ShowSummary` (only a name); stays text |
| Home Discover cards | `HomeView.swift:~600` | artist, date, venue | card-level click only | yes `home.discover.link.{artist,date,venue}` | |
| Home Favorites / Surprise me / Browse playlists | `HomeView.swift` | artist | n/a | unchanged | Not a date/artist/venue rendering; the control is its own destination |
| Listening (In progress + History) | `ListeningView.swift:~212` | artist, date, venue | row-level click only | yes `listening.link.{artist,date,venue}` | Playlist / external rows name no show and keep plain text |
| Show detail header | `ShowDetailView.swift:~154` | artist | no | yes `show.link.artist` | |
| Show detail header | `ShowDetailView.swift:~166` | venue | no | yes `show.link.venue` | |
| Show detail header | `ShowDetailView.swift:~159` | date | no | no | It is the page the user is already on |
| Show detail header | `ShowDetailView.swift:~591` | tag | no | yes `show.link.tag.<slug>` | Opens `TagView` for phish.in tags; search and show-list tag badges stay D206 filters |
| Show detail track rows | `ShowDetailView.swift:~787` | tag | no | yes `show.link.tag.<slug>` | Opens `TagView` for phish.in track tags (#988) |
| Show detail header | `ShowDetailView.swift:~205` | tour | no | no | No tour → period mapping in `ShowSummary`; follow-up |
| Show detail breadcrumb bar | `ShowDetailView.swift:107-123` | artist, year, date | no | no | Duplicates the header directly below it; the toolbar breadcrumb (`Breadcrumb.swift`) already navigates |
| Player bar | `PlayerRailView.swift:~128` | artist | no (identity block opened Now Playing) | yes `playerbar.link.artist` | |
| Player bar | `PlayerRailView.swift:~131` | date | no | yes `playerbar.link.date` | |
| Player bar | `PlayerRailView.swift:~136` | venue | no | yes `playerbar.link.venue` | Falls back to plain "Live Concert" when the show has no venue |
| Expanded Now Playing | `ExpandedNowPlayingView.swift:~163` | artist, date | no | yes `nowplaying.link.{artist,date}` | |
| Expanded Now Playing | `ExpandedNowPlayingView.swift:~171` | venue | no | yes `nowplaying.link.venue` | Plain text when no show is loaded (external sources) |
| Search: track rows | `SearchView.swift:~370` | artist, date, venue | row-level click only | yes `search.link.{artist,date,venue}` | Artist is always Phish (phish.in tracks) |
| Search: show rows | `SearchView.swift:~470` | artist, date, venue | row-level click only | yes `search.link.{artist,date,venue}` | |
| Search: slice (artist period) rows | `SearchView.swift:~640` | artist | row-level click only | yes `search.link.artist` | The period label is the row's own destination, so it is not a second link |
| Search: artist rows | `SearchView.swift:~585` | artist | the row is the link | unchanged | |
| Artist page period list | `PeriodsView.swift` | period label | row is the link | unchanged | |
| Artist page show list (`ShowsView`) | `ShowsView.swift:~80` | venue | no | yes `shows.link.venue` | |
| Artist page show list (`ShowsView`) | `ShowsView.swift:~65` | date | the row is the link | unchanged | A second link to the same place adds nothing |
| Venue page rows | `VenueView.swift:~37` | artist, date | the row is the link | unchanged | Row opens the show |
| Local playlist track rows | `LocalPlaylistView.swift:~80` | date, venue | no (row plays) | yes `playlist.link.{date,venue}` | |
| Local playlist track rows | `LocalPlaylistView.swift:~80` | artist | not shown | no | Rows store only the backend slug, no display name or catalog ref worth a breadcrumb |
| Public playlist track rows | `PublicPlaylistsView.swift:~124` | date, venue | no (row plays) | yes `playlist.link.{date,venue}` | Artist is always Phish and not rendered |
| Library table (`LocalPlaylistsView`) | `LocalPlaylistsView.swift:~365,416` | artist, show subtitle | row-level click only | no | `LibrarySourceItem` carries display strings, not refs; needs structured fields. Follow-up |
| Public playlists list | `PublicPlaylistsView.swift:~43` | author | n/a | no | Author is a phish.in user, not an artist |

Verification: `EntityLink` hover underline / pointing-hand cursor and "a click on a link does not also trigger the row" are visual and need a human on the Mac. The XCUITest cases (`testDateLinkOpensTheShow`, `testArtistLinkOpensTheArtist`, `testVenueLinkOpensTheVenue`) and the `entity-links` smoke journey exercise the click-throughs. XCUITest automation mode times out on the mini's build host, so CI's `macos-build` job (`macos-tests.yml`, hosted `macos-15`) is the run of record (#938).

### Parent-evidence (#905 criterion, #938)

- met: Mac XCUITest exercises a date link — `testDateLinkOpensTheShow` passed (9.362 s), CI run 48556203590, job `macos-build`.
- met: Mac XCUITest exercises an artist link — `testArtistLinkOpensTheArtist` passed (10.152 s), CI run 48556203590, job `macos-build`.
- met: Mac XCUITest exercises a venue link — `testVenueLinkOpensTheVenue` passed (8.903 s), CI run 48556203590, job `macos-build`.
- met: Android Robolectric UI test exercises date, artist and venue links — `EntityLinkUiTest` 10 tests, 0 failures, in `./gradlew testDebugUnitTest` (exit 0) on the #938 branch rebased onto `main` 73661da.
- met: the `entity-links` smoke journey exists on both platforms (`scripts/smoke/`).
- pending: full `CouchTourUITests` suite green. Run 48556203590 showed `Executed 24 tests, with 3 failures`, none of them entity-link tests (rail width, external-source heart, show-detail wide layout). #938 fixes those; the `macos-build` result on the pushed head is the confirmation.
