# Money App

A personal iPhone app that answers one question: what does my life cost, and
am I saving enough? It reads statements from UK accounts, sorts every payment,
and compares life in London with life abroad. Your transactions stay on the phone.

<p align="center">
  <img src="Docs/demo.gif" width="300" alt="Walkthrough of Money App: monthly overview, the payments behind a figure, the savings goal, leaving a category out of the average, before and after the move, and confirming a Grab charge">
</p>

*Recorded in the iOS simulator with invented data, sped up 1.6×: the monthly
overview, the payments behind a figure, the savings goal, taking a category out
of the average, UK against now, and confirming a guessed Grab charge.*

## What it does

- **The big picture.** Each month splits into London home, living abroad,
  family and everything else. Tap any figure to see the payments behind it.
- **Slice the spending.** By category, country, region and period. Averages use
  completed months only, so a half-finished month never drags them down.
- **Leave things out.** Tap the tick beside a category, such as a loan that has
  ended, and the total, average and chart follow.
- **UK vs now.** The average month before the move against the average since, on
  core costs: one-off and temporary spending is left out until you switch it on
  behind the cog.
- **A savings goal.** Set a yearly target and a day rate. The app shows whether
  you're on pace, the days to invoice each month, and the days off left after
  weekends and bank holidays in England.
- **Food or taxi?** Grab charges don't say. The app guesses, checks the guess
  against Grab receipts in Gmail, and leaves the rest for you to swipe.
- **Costs where they belong.** Yearly insurance is spread over twelve months,
  moves between your own accounts don't count, and withdrawn cash can be
  labelled with what it bought.

## How it works

| Part | What it is |
|---|---|
| [`Money/`](Money) | The app: SwiftUI, Swift Charts and SwiftData |
| [`MoneyCore/`](MoneyCore) | Importers, category rules and calculations, as a Swift package with tests |
| [`tools/extract_statements.py`](tools/extract_statements.py) | Turns PDF statements into one CSV |
| [`DemoTour/`](DemoTour) | The scripted walkthrough behind the GIF |

The extractor reads Barclays, Barclaycard and Revolut PDFs. It checks each
statement against its own printed totals and balances, then chains statements
end to start, so a missing or duplicated one is reported.

## Build and run

Needs Xcode 26 and an iPhone or simulator on iOS 18 or later.

```bash
brew install xcodegen poppler
xcodegen generate
open Money.xcodeproj
```

To run on a phone, put your Apple team ID in `Personal/Signing.xcconfig`:

```
DEVELOPMENT_TEAM = XXXXXXXXXX
```

To look around without statements, use **Import → Load demo data**.

## Import your statements

1. Put the PDFs in `data/barclays`, `data/barclaycard` and `data/revolut`.
2. Run `python3 tools/extract_statements.py` and read the report it prints.
3. Copy `data/extracted/transactions.csv` to the phone and open it from **Import**.

Importing the same period twice is safe. `data/` and `enablebanking/` are
ignored by git: they hold bank statements and a private key.

## Your own rules

The built-in rules know chains, airlines and utilities, not the people and places
you pay. Copy [`Docs/PersonalRules.example.json`](Docs/PersonalRules.example.json)
to `Personal/PersonalRules.json`, add yours, and run `xcodegen generate` again.
You can also set any payment's category in the app.

`Personal/` is ignored by git, and the app builds without it.

## Gmail receipts

Optional and read-only. Create an iOS OAuth client in Google Cloud for your
bundle ID, enable the Gmail API, and paste the client ID under **Import →
Gmail**. The app only requests mail from Grab, accommodation sites and airlines,
and keeps what it reads on the phone.

## Tests

```bash
cd MoneyCore && swift test
```

`tools/record_demo.sh` replays the walkthrough on a temporary simulator and
rebuilds the GIF (needs `ffmpeg`).

## Caveats

This is a personal project, built around one set of accounts. There is no
live bank feed: the app has code for Enable Banking, but that service does not
cover UK accounts.
