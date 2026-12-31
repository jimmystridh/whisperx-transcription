# 🎙️ WhisperX Automated Transcription System

<div align="center">

**Transform your audio recordings into accurate transcripts with speaker identification**

[![Python 3.9+](https://img.shields.io/badge/python-3.9+-blue.svg)](https://www.python.org/downloads/)
[![WhisperX](https://img.shields.io/badge/WhisperX-3.1+-green.svg)](https://github.com/m-bain/whisperX)
[![macOS](https://img.shields.io/badge/platform-macOS-lightgrey.svg)](https://www.apple.com/macos/)

</div>

---

## ✨ Features

- 🤖 **Smart Language Detection** - Automatically detects Swedish and English (for optimal alignment models)
- 👥 **Speaker Diarization** - Identifies who said what in multi-speaker recordings (Swedish works without HF_TOKEN)
- 🔄 **Automated Workflow** - Drop files → Get transcripts → Files archived
- 📱 **Native Notifications** - macOS notifications for processing status
- 📄 **Multiple Formats** - Default TXT output, customizable to include JSON, SRT, VTT, and TSV
- ⚡ **Optimized Performance** - float32 compute type for better quality (configurable)
- 🛡️ **Production Ready** - Built with uv for reliable dependency management

## 🚀 Quick Start

### Prerequisites
- **macOS only** (notifications and system integration)
- Python 3.9-3.12
- [uv](https://docs.astral.sh/uv/getting-started/installation/) package manager
- [HuggingFace account](https://huggingface.co/join) for speaker diarization (optional for Swedish)

### Installation

```bash
# Clone this repository
git clone https://github.com/jimmystridh/whisperx-transcription.git
cd whisperx-transcription

# Install dependencies
uv sync

# Configure your HuggingFace token (optional for Swedish)
cp .env.sample .env
# Edit .env and add your HF_TOKEN from https://huggingface.co/settings/tokens
# Note: Swedish diarization works without HF_TOKEN
```

### Test Drive

```bash
# Test with a single file
uv run python transcribe.py path/to/your/audio.m4a

# Start automatic processing
uv run python watcher.py
```

That's it! Drop audio files in `incoming/` and watch the magic happen! ✨

## Implementations

This repository contains two processing paths that share `incoming/`, `transcripts/`, `recording_archive/`, and `~/.whisperx/history.json`:

| Path | Engine | Best for |
|------|--------|----------|
| Python CLI/watcher | WhisperX, PyTorch, Pyannote | CUDA systems, scripting, and the established production workflow |
| Native `WhisperBar` app | Argmax WhisperKit + SpeakerKit, Core ML | Apple Silicon Macs, local menu-bar operation, and no Python daemon |

Do not run the Python watcher and the native app at the same time. Both consume the same incoming queue.

### Native macOS app

The native app requires macOS 14 or later and Swift 6/Xcode 16 or later. Its Argmax dependency is locked to version 1.1.1 and Codex SDK for Swift to version 0.1.0 in `WhisperBar/Package.resolved`.

```bash
cd WhisperBar
swift test
swift run WhisperBar
# Or create an ad-hoc signed app bundle:
./Scripts/package_app.sh
```

The first transcription downloads the selected WhisperKit model and SpeakerKit's Pyannote v4 Core ML models. Processing then remains on-device. By default, the app:

- auto-detects the language, with Swedish and English overrides in Settings;
- publishes a fast Base-model draft before refining it with the selected final model;
- creates TXT, JSON, SRT, VTT, and TSV output;
- performs word-level speaker attribution, unless diarization is disabled or the filename contains `-nospeakers`;
- waits for incoming files to stop changing before enqueueing them;
- archives originals without overwriting existing recordings;
- supports cancelling the active transcription from the menu;
- includes a speaker-review window for identifying diarized speakers;
- stores model, language, diarization, compute, and output preferences between launches.

Automatic meeting recording is enabled by default. WhisperBar watches visible and minimized meeting windows for Google Meet, Microsoft Teams, Zoom, and Webex, and detects Slack Huddles when Slack is both capturing the microphone and playing call audio. Once a call is recording, switching its browser tab or window away keeps the recording going for as long as the meeting app is still using the microphone. After confirming a meeting is present, it records the meeting application's audio together with the microphone. While the call is still active, the Base model processes the mixed system and microphone audio in overlapping chunks and continually rewrites stable, searchable TXT and JSON draft files. The menu shows the live excerpt count and an **Open** action as soon as the first chunk is ready. Closing the meeting window, leaving the call, or choosing **Stop and Transcribe** mixes both sources into an M4A and immediately hands that recording to the final transcription pipeline.

Choose **Start Recording** from the menu bar to record on demand, even with automatic meeting detection off. The microphone menu lets you keep **System Default** or choose a specific input. Enable **Include System Audio** to also capture audio playing in other apps. Choose **Stop and Transcribe** to save and transcribe the recording, or **Abort** to discard it.

**Record with Preset → Manage Presets…** saves a named microphone, system audio choice, transcription language, privacy label, and recording type. The starter presets are **Private Diary** (microphone, local only) and **Work Meeting** (microphone and system audio). Choose one preset for the optional global **⌃⌥⌘R** shortcut. Press once to start and again to stop and transcribe. It won't stop an unrelated recording. A missing pinned microphone prevents the recording from starting.

**Local only** disables Luna, hosted notes, Google Docs and Obsidian exports, and all rules for that recording, including when reprocessed. A Private label by itself doesn't do this. The policy is stored with each recording. Changing the preset affects future recordings only. Audio and transcripts still use your configured folders, so choose folders outside cloud sync if needed. To route diary entries automatically, turn off Local only for that preset, enable **Apply matching rules automatically**, and set up a Private + Diary rule. Leave automatic Luna off if you don't want titles sent for classification.

The floating recorder shows the timer, microphone and (when enabled) system levels. **Pause** skips both inputs, including the live transcript. **Mark** saves a bookmark on the recording timeline, excluding pauses. These controls are also in the menu bar. Click a bookmark in the Library to seek to it. The capture report flags missing or silent audio, unexpectedly short tracks, possible clipping and interruptions. If a selected input disconnects, WhisperBar tries the default microphone and notifies you. Check the levels after a device change.

**Settings → Recording** chooses what to keep for each capture type: mixed M4A (default), mix plus separate CAF tracks in `recording_archive/Tracks`, or transcript only. Retention uses the preset type at capture start, Meeting for automatic calls, and Other for manual recordings without a preset. Changing a label later does not delete audio. Transcript only removes the mix after successful final transcription, disabling playback, reprocessing and rules that require audio. Imported files are unaffected. Use the capture report to reveal retained tracks in Finder.

During capture, WhisperBar warns about 30 seconds of silence on an expected input, stalled audio levels, and low disk space. Muting in Meet suppresses microphone silence warnings when detected. On launch or after a failed capture, **Recover Recordings…** appears if raw tracks remain. **Recover & Transcribe** creates a separate local-only recording from readable tracks, with approximate alignment. The original files stay under `~/Library/Application Support/WhisperBar/MeetingCapture`. Use **Show Files** to inspect them.

With the optional **WhisperBar for Google Meet** Chrome extension, a Google Meet recording follows what you do in Meet: WhisperBar records the microphone Meet is using, records silence on your side while you are muted in Meet (other participants are still recorded), and stops as soon as you leave the call even if the tab stays open. Load it once from `chrome://extensions` → **Developer mode** → **Load unpacked** → `WhisperBar/ChromeExtension`. The extension only talks to WhisperBar on `127.0.0.1:47842`, sending the meeting code, tab title, whether you are in the call or muted, and the microphone's name; WhisperBar accepts reports only from the extension's fixed ID. Its toolbar badge shows **ON** or **MUTE** during a call and **OFF** when WhisperBar isn't running.

Every transcript also has an editable meeting note, and the **Library** is where you read and edit it. Pressing a recording in the menu opens the library with that meeting note selected instead of a separate window. Each note shows the matched calendar details, the generated meeting notes, a free-form Markdown editor, and the searchable transcript, supports a manually chosen title, allows correcting individual transcript lines, and autosaves (⌘S saves immediately) without modifying generated transcript data. Choose **Take Meeting Notes** as soon as recording starts—before the first live transcript excerpt exists—to write in a dedicated live note window until the first excerpt lands in the library. Notes are written to `transcripts/notes/<transcript>.md` with a small `.note.json` metadata sidecar. The title and notes remain attached while the live draft updates and when the final model replaces it, and menu search includes filenames, custom titles, and note text. TXT and JSON remain enabled because the note view uses them as its stable human-readable and structured transcript companions.

Choose **Open WhisperBar** (⌘L) for the full workspace. **Inbox** highlights drafts, errors, failed rules, capture warnings, unclassified recordings and out-of-date notes. **Library** indexes structured transcripts and legacy TXT files on disk beyond the 50 recent history entries. Search across the transcript, speakers, invitees, titles, filenames, and manual and generated notes. Combine filters for privacy, type, language, age, notes, drafts, or failures. **Diary** limits the library to diary entries.

**Meetings** groups recurring calendar meetings by account, calendar, title, conference link (or event identifier) and privacy label. Choose **Review previous meeting & open actions** in an alert for a private prep view. **Actions** reads commitments from generated notes, including earlier English and Swedish action tables. Search owners and deadlines, mark items done or reopen them. Completion is stored in the note sidecar by action text and owner. Rewording or translating the action can create a new item. **People** combines calendar invitees and confirmed speaker labels by name, with previous conversations, topics, possible 1:1 summaries, open questions and commitments. An invitation alone does not establish attendance.

**Ask** searches passages in final transcripts locally using weighted keywords and optional on-device semantic matches in Swedish and English. If the Apple language model isn't installed, choose **Download Apple language model…** or stay in keyword mode. The first semantic search builds a cancellable index; later searches reuse unchanged vectors in `~/Library/Application Support/WhisperBar/SearchIndex/<scope>`. The index stores vectors and fingerprints, not passage text. Semantic results are approximate; check the linked passage. Start in Work or switch to Private; unclassified recordings are excluded. Open a match to jump to its timestamp when available. The optional **Ask Luna** step asks for confirmation before sending the question and up to ten matching excerpts to your configured Codex provider. Local-only recordings and plain-text-only matches are excluded from that step. Answers link back to the supplied excerpts.

**Processing** shows the current transcription stage, waiting files, failures, cancellations and the last 50 completed jobs. Cancel a job or retry it using its captured model and language settings. The queue lives in `~/.whisperx/processing-queue.json`. Interrupted jobs restart from audio when the engine starts; failed and cancelled jobs stay on hold. Missing or changed originals are never silently substituted. Reprocessing keeps its original recording and note identity.

**Settings → General & Calendar → Prepare meeting briefings locally** prepares context 5–120 minutes before eligible meetings (default 30). Look for **Meeting briefing ready** in the menu bar or open **Meetings**. A briefing draws on the matched series' previous summaries, decisions, open questions and incomplete commitments. It works independently of full-screen alerts. No transcript is sent for briefing generation.

**Settings → Obsidian** connects existing vault folders containing `.obsidian`. Select distinct, non-nested Work and Private vaults. Use the book button in a recording to publish once, or enable **Auto-publish** per vault for future changes. This writes linked Markdown under `WhisperBar/{Recordings,People,Decisions,Daily}` inside the selected vault. Diary entries include your notes in the daily page. Other daily entries include summaries and action status. No audio or raw transcript is copied. Drafts, unclassified and local-only recordings are excluded; stale generated notes must be regenerated first.

Obsidian publishing is one-way. Write your own text **outside** the WhisperBar comment markers. Editing a managed block stops updates to protect your edits. Disconnecting a vault does not delete published pages. After a scope or vault change, previously published recordings are blocked from being copied to another destination. Vault sync services may replicate these files; choose destinations accordingly.

**Settings → Local voice profiles** is off by default. Enable it before a diarized recording or reprocess an existing one. In **Review Speakers**, name a speaker and explicitly choose to save their profile with permission. Unsaved SpeakerKit samples are memory-only; saved profiles are scoped to Work or Private and individually deletable in Settings. Suggestions use voice similarity and calendar invitees. The separate “Me” hint uses microphone-only activity, not a saved voice profile. All names require confirmation. Under **Vocabulary**, add spelling corrections for future final transcripts or opt to remember a short correction while editing a line. Whole-word and phrase replacements apply across languages and privacy labels. Profiles and vocabulary stay in `~/Library/Application Support/WhisperBar/Personalization.json` and are not included in transcript exports.

For archived audio, play, scrub, rewind ten seconds, or change speed in the Library. Click a line's timestamp to listen from that point. Newly generated discussion points, decisions, and actions can include source timestamps. Click a timestamp to jump to the transcript and play the audio if available. After editing or reprocessing, regenerate notes to refresh stale references.

After an eligible final transcript is ready, WhisperBar automatically uses [Codex SDK for Swift](https://github.com/jimmystridh/codex-sdk-swift) to create structured meeting notes. Swedish transcripts produce Swedish notes by default and English transcripts produce English notes; **Generate Notes** in the Transcript Library or the live note window can regenerate them in Swedish or English on demand. The generated summary, discussion points, decisions, action-item table, open questions, and risks are stored separately from **My Notes**, so regeneration never overwrites handwritten material. **Settings → Automatic Meeting Notes** controls automatic notes. Diary and Other recordings require an explicit workflow default or preset override for automatic notes. Rules that explicitly require notes can also trigger generation.

In **Settings → AI workflows**, customize the Meeting, 1:1, Standup, Brainstorm and Diary workflows or add your own. The prompt controls editorial emphasis. The Markdown template can use `{{title}}`, `{{summary}}`, `{{discussion}}`, `{{decisions}}`, `{{actions}}`, `{{questions}}` and `{{risks}}`. Sections include localized headings. Structured results remain available to Actions, People and briefings even when hidden from the template. The Library's Generate Notes menu lets you override the preset or type default for one generation. Local-only always takes precedence.

Meeting-note generation requires an installed, authenticated `codex` CLI. WhisperBar checks `WHISPERBAR_CODEX_PATH`, the app's `PATH`, `~/.local/bin/codex`, and common Homebrew locations. Each generation uses an ephemeral, read-only, no-approval Codex thread and closes the connection afterward. Transcription and diarization remain on-device, but generating meeting notes sends the transcript, handwritten notes, and relevant calendar context to the model provider configured in Codex.

#### Recording titles, labels, and rules

Use **Classify with Luna** on a final transcript to suggest a title and classify the recording as **Private** or **Work**, with a type of **Diary**, **Meeting**, or **Other**. Luna can return **Needs Review** for ambiguous recordings. Calendar and manually edited titles are kept, with an option to use Luna's suggestion in the label menu. Preset and manually set labels take priority over Luna. Correct labels in the Library and choose **Rules & Receipts…** to preview matching actions, see previous deliveries and errors, and reveal exported files in Finder. Opening this preview does not run actions. **Apply Ready Actions** runs unattempted matches.

**Settings → Recording Workflow → Automatic Luna Titles & Classification** runs this workflow for new recordings after the final transcript is saved. It sends the final text and any matched calendar title to `gpt-6-luna` through your configured Codex provider. It starts off. When enabled, automatic meeting notes are generated for meetings and other recording types explicitly enabled in AI workflows. Existing transcripts can be classified individually. Reprocessing does not re-run rules.

Choose **Settings → Recording Workflow → Edit Recording Rules…** to create, enable, reorder, and remove rules. Only select trusted executables. **Edit Rules JSON…** opens the same configuration at `~/Library/Application Support/WhisperBar/RecordingRules.json`. It starts as an empty list. For example:

```json
[
  {
    "id": "private-diary",
    "name": "Private diary transcripts",
    "privacy": "private",
    "kind": "diary",
    "action": { "type": "copyTranscript", "directory": "~/Documents/Diary" }
  },
  {
    "id": "work-meeting-notes",
    "name": "Work meeting notes",
    "privacy": "work",
    "kind": "meeting",
    "action": { "type": "exportNotes", "directory": "~/Documents/Work/Meeting Notes" }
  },
  {
    "id": "diary-script",
    "name": "Process diary entries",
    "privacy": "private",
    "kind": "diary",
    "action": { "type": "runScript", "executable": "~/bin/process-diary", "arguments": [] }
  }
]
```

Each rule requires `privacy` (`private` or `work`). Leave out `kind` to match all recording types within that privacy label. Rules run in file order. Set `enabled` to false to pause one. **Needs Review** never matches. Ordinary runs skip previously attempted rule IDs. Use **Retry…** for one failed or interrupted action after checking for partial files or script side effects. This uses the currently displayed rule and never repeats a completed action.

- `copyTranscript` copies the final TXT and `copyAudio` copies the original archived recording. Both take `directory`. Copies leave the original files available in WhisperBar.
- `exportNotes` writes standalone Markdown to `directory`, generating meeting notes first when needed. This uses the configured Codex provider.
- `runScript` launches your executable directly. The first argument is a temporary JSON manifest with `ruleID`, `documentID`, `title`, `privacy`, `kind`, `transcriptPath`, `structuredTranscriptPath`, and, when available, `recordingPath` and `notesPath`. Configured `arguments` follow literally. Use `"requiresGeneratedNotes": true` in the action to guarantee that notes are available. The manifest and exported notes are available for the duration of the script, with a five-minute limit. Only point rules at scripts you intend to run on matching recordings.

Generated notes can be exported from the Transcript Library or the live note window with **Google Docs…**. WhisperBar creates a formatted pageless document in a selected Google account and lets you keep it private, share it with every eligible calendar participant, or choose individual participants. Declined invitees, non-participants, attendees without email addresses, and the current user are never selected automatically. Selected recipients are added as editors and receive Google Drive's sharing notification.

Google Docs export uses the authenticated [`gog`](https://github.com/steipete/gogcli) Google Workspace CLI so WhisperBar never reads or stores Google refresh tokens. Connect an account in the export window, or configure it beforehand with `gog auth add name@example.com --services docs,drive --drive-scope file`. WhisperBar checks `WHISPERBAR_GOG_PATH`, the app's `PATH`, `~/.local/bin/gog`, and common Homebrew locations. The latest exported document link and sharing result are saved in the meeting note's metadata sidecar.

When recording begins, WhisperBar posts a dismissible notification with **Take Notes**, **Stop & Transcribe**, and **Abort Recording** actions. Aborting stops system and microphone capture, cancels live transcription, removes temporary audio, and does not enqueue a recording. Stopping preserves the recording and runs the normal final transcript pipeline.

WhisperBar uses macOS EventKit to connect to Google calendars already configured under **System Settings → Internet Accounts**. After Calendar permission is granted, it matches an active call to nearby calendar events using the meeting time, Google Meet/Teams/Zoom/Webex/Slack join URL, and meeting code. A match supplies the meeting-note title, schedule, organizer, invitees, calendar, account, and join link. Manually edited titles and notes always win over later calendar enrichment. WhisperBar only reads calendar data; it does not store Google OAuth credentials or send calendar data off-device. Connection status and shortcuts to Calendar Privacy and Internet Accounts are available under **Settings → Google Calendar**.

The packaged app asks for Screen & System Audio Recording and Microphone access when those permissions are first needed. Browser meetings are captured at the browser-application level because macOS exposes application audio rather than per-tab audio, so audio playing in another tab of the same browser may also be recorded. Automatic recording can be disabled in Settings.

The packaging script uses the first available Apple Development or Developer ID Application certificate so macOS permissions survive rebuilds. Set `WHISPERBAR_SIGNING_IDENTITY` to choose a different certificate, or to `-` for ad-hoc signing.

To turn anonymous diarization labels into names, choose **Review Speakers in Latest Transcript**, click a diarized transcript in the recent list, or choose **Review a Transcript…**. The review window groups every excerpt by speaker in chronological order, supports searching within one speaker's statements, and applies a name such as `Jimmy` to every segment and word attributed to that speaker. Renames are saved immediately to every existing JSON, TXT, SRT, VTT, and TSV companion, with one-step undo available while the window remains open. Existing Python WhisperX and native Argmax JSON transcripts are both supported.

Fast drafts are enabled by default. Meeting recordings publish their first draft during the meeting; manually added files publish one after the complete file becomes available. Both use the multilingual 127 MB Base model without diarization, produce searchable TXT and JSON, and mark the history entry as **DRAFT**. The in-app transcript preview is searchable and refreshes automatically. After a meeting ends or a file draft completes, WhisperBar runs the selected final model and speaker diarization before atomically rewriting the same individual files and changing the same history record to **FINAL**. This keeps paths stable for review scripts and AI automation instead of creating duplicate draft/final transcript names. JSON consumers can distinguish revisions through `transcriptPhase` (`draft` or `final`) and `modelName`; TXT and JSON are always emitted when the two-pass workflow is enabled. If final refinement fails, the successful draft remains available with the failure recorded in history.

On the Apple M4 Pro used for validation, Base transcribed a 453.66-second meeting in 29.27 seconds including model load, or 15.5× real time. A production live-session test published Base-model text while the session remained active, and a real Swedish two-pass test published its complete-file draft after 9.63 seconds, kept it readable throughout Large v3 Turbo's first-use Core ML optimization, and replaced it with the final result at the same paths. The live model unloads when the meeting ends; the final pipeline also unloads idle models after 30 seconds. Choose another fast draft model or disable **Fast Draft Before Final** in Settings if desired.

Set `WHISPERX_HOME=/path/to/project` before launching to use a project directory other than `~/Documents/whisperx-transcription`.

WhisperKit supplies word timestamps directly; unlike the Python WhisperX path, the native path does not run a separate language-specific Wav2Vec alignment pass. Both paths produce the same five file formats and core segment fields, but their JSON metadata is not byte-for-byte identical. Timestamp and diarization results should be benchmarked on representative Swedish and English recordings before replacing the Python path entirely.

### Native language validation

The opt-in end-to-end test synthesizes deterministic English and Swedish M4A recordings with macOS system voices, enters through the native file watcher, and runs the production WhisperKit and SpeakerKit pipeline. It requires automatic language detection, at least 90% language confidence, at most 10% word error rate, word timestamps, one-speaker attribution, all five outputs, archiving, and successful history records.

```bash
cd WhisperBar
WHISPERBAR_RUN_INTEGRATION_TESTS=1 \
WHISPERBAR_VALIDATION_ROOT=/tmp/whisperbar-native-validation \
swift test --filter NativeLanguageIntegrationTests/testEnglishAndSwedishEndToEnd
```

The first run downloads and specializes the configured Core ML models. Subsequent runs use Apple's compiled-model cache. The validation performed on 2026-07-16 with `openai_whisper-large-v3-v20240930_turbo_632MB` produced 0.000 English WER and 0.053 Swedish WER. The Swedish difference was the valid orthographic form `Idag` instead of the prompted `I dag`.

## 📁 Project Structure

```
whisperx-transcription/
├── 📂 incoming/           # Drop new recordings here
├── 📂 transcripts/        # Your transcripts appear here
├── 📂 recording_archive/  # Processed files stored here
├── 🐍 transcribe.py       # Core transcription engine
├── 👀 watcher.py          # File monitoring daemon
├── 🖥️  WhisperBar/         # Native Argmax/Core ML menu-bar app
├── ⚙️  .env               # Your configuration
├── 📦 pyproject.toml      # Project dependencies
└── 📖 README.md          # This guide
```

## 💡 How It Works

1. **Drop** audio files into the `incoming/` folder
2. **Detection** - System detects language and loads optimal models
3. **Transcription** - WhisperX processes with timestamps and alignment
4. **Diarization** - Identifies different speakers (if enabled)
5. **Output** - Multiple format files saved to `transcripts/`
6. **Archive** - Original files moved to `recording_archive/`
7. **Notify** - macOS notification confirms completion

## 🎯 Usage Modes

### 🤖 Automatic Mode (Recommended)
Perfect for ongoing transcription needs:
```bash
uv run python watcher.py
```
- **Processes existing files first** (no need to move files around)
- Monitors `incoming/` folder continuously
- Processes files as soon as they're added
- Sends macOS notifications for each completed transcription

### 🔧 Manual Mode
For one-off transcriptions:
```bash
uv run python transcribe.py my-recording.m4a -o ./transcripts
```

### 📦 Batch Processing
Process existing files all at once:
```bash
uv run python watcher.py --process-existing --once
```

## 🎛️ Configuration Options

### Transcription Options
```bash
uv run python transcribe.py [file] [options]
  -o, --output DIR      Output directory (default: ./transcripts)
  -l, --language CODE   Force language (sv/en, auto-detected by default)
  --no-diarize         Skip speaker identification
  --device DEVICE      cpu or cuda (default: cpu)
  --formats FORMAT     Output formats (default: txt)
  --all-formats        Generate all output formats
```

### Watcher Options
```bash
uv run python watcher.py [options]
  --incoming DIR        Watch directory (default: ./incoming)
  --transcripts DIR     Output directory (default: ./transcripts)
  --archive DIR         Archive directory (default: ./recording_archive)
  --process-existing    Process files already in incoming/
  --once               Process once and exit (don't watch)
```

## 🎵 Supported Formats

| Format | Extension | Notes |
|--------|-----------|--------|
| MPEG-4 Audio | `.m4a` | Recommended |
| MPEG-4 Video | `.mp4` | Audio extracted |
| QuickTime | `.mov` | Audio extracted |
| WAVE | `.wav` | Uncompressed |
| MP3 | `.mp3` | Compressed |
| FLAC | `.flac` | Lossless |
| OGG | `.ogg` | Open source |

## 🌍 Language Support

**Smart Detection:** The system automatically detects Swedish vs English to select optimal alignment models.

| Language | Alignment Model | Auto-Detection | Diarization |
|----------|----------------|----------------|-------------|
| 🇸🇪 Swedish | `KBLab/wav2vec2-base-voxpopuli-sv-swedish` | ✅ Supported | No HF_TOKEN needed |
| 🇺🇸 English | `WAV2VEC2_ASR_LARGE_LV60K_960H` | ✅ Supported | Requires HF_TOKEN |
| 🌐 Others | English model (fallback) | ❌ Manual only | Requires HF_TOKEN |

**Note:** Language detection currently focuses on Swedish/English optimization. Other languages require manual specification with `-l` flag.

## 📄 Output Formats

By default, each audio file generates **TXT output** (customizable):

| Format | File | Description |
|--------|------|-------------|
| 📝 Plain Text | `filename.txt` | Clean transcript with speaker labels |
| 🔧 JSON | `filename.json` | Full metadata, timestamps, confidence scores |
| 🎬 SRT | `filename.srt` | Subtitle format for video players |
| 🌐 WebVTT | `filename.vtt` | Web-compatible subtitle format |
| 📊 TSV | `filename.tsv` | Spreadsheet-friendly with precise timings |

### Example Output Structure
```
transcripts/
├── meeting-2025-01-15.txt     # [Speaker 1] Welcome everyone...
├── meeting-2025-01-15.json    # {"segments": [{"start": 0.5, ...}]}
├── meeting-2025-01-15.srt     # 1\n00:00:00,500 --> 00:00:03,200\n...
├── meeting-2025-01-15.vtt     # WEBVTT\n\n00:00:00.500 --> 00:00:03.200\n...
└── meeting-2025-01-15.tsv     # start    end    speaker    text
```

## 🔔 macOS Notifications

Stay informed with native notifications:

- **🚀 Processing Started** - When transcription begins
- **✅ Transcription Complete** - With language, duration, and speaker info
- **❌ Processing Failed** - Error details for troubleshooting

<div align="center">
<img src="https://via.placeholder.com/400x100/007ACC/FFFFFF?text=🔔+Transcription+Complete!+Swedish+•+3m+42s+•+2+speakers" alt="Notification Example" />
</div>

## 🛠️ Advanced Setup

### GPU Acceleration (CUDA)
```bash
# Note: Primarily tested on macOS (CPU-only)
# GPU support available but not extensively tested on macOS
uv sync --extra gpu  # Install CUDA support
uv run python transcribe.py file.m4a --device cuda
```

### Performance Benchmarking
```bash
# Compare different configurations (float32 is now default)
uv run python benchmark.py audio.m4a
uv run python benchmark.py audio.m4a --compute-types "float32,int8,float16"
```

### Development Mode
```bash
uv sync --extra dev   # Install Jupyter, matplotlib, etc.
```

### Run as Background Service
Set up automatic startup with launchd:

```bash
# Create service file
cat > ~/Library/LaunchAgents/com.user.whisperx-watcher.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.user.whisperx-watcher</string>
    <key>ProgramArguments</key>
    <array>
        <string>uv</string>
        <string>run</string>
        <string>python</string>
        <string>watcher.py</string>
    </array>
    <key>WorkingDirectory</key>
    <string>/path/to/your/whisperx-transcription</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/path/to/your/whisperx-transcription/watcher.out.log</string>
    <key>StandardErrorPath</key>
    <string>/path/to/your/whisperx-transcription/watcher.err.log</string>
</dict>
</plist>
EOF

# Start service
launchctl load ~/Library/LaunchAgents/com.user.whisperx-watcher.plist
```

## 🔍 Troubleshooting

### Common Issues

| Issue | Solution |
|-------|----------|
| "HF_TOKEN not found" | Create `.env` file with your HuggingFace token (not needed for Swedish) |
| "CUDA not available" | Normal on Mac - system automatically uses CPU |
| Files not processing | Check file format, ensure complete upload, verify macOS compatibility |
| Slow processing | Use benchmark tool to find optimal settings for your hardware |
| No notifications | Check macOS notification permissions in System Preferences |
| Language detection issues | Currently optimized for Swedish/English only - use `-l` flag for others |

### Debug Logs
Monitor system activity:
```bash
tail -f transcription.log    # Transcription process
tail -f watcher.log         # File monitoring
```

### Test Setup
```bash
# Quick system test
uv run python transcribe.py --help
uv run python watcher.py --help

# Process test file
uv run python watcher.py --process-existing --once
```

## 🚀 Performance Tips

- **🕐 Timing**: Run during off-hours for CPU-intensive tasks
- **📁 File Size**: Split very long recordings (>2 hours) for better processing
- **🔄 Batch Mode**: Use `--process-existing` for multiple files
- **💾 Storage**: Archive old transcripts to save disk space

## 📝 Example Workflow

Here's a typical day with the system:

```bash
# Morning: Start the watcher
uv run python watcher.py

# During the day: Drop recordings in incoming/
# - meeting-notes.m4a
# - interview-candidate.mov  
# - conference-call.wav

# System automatically:
# ✅ Detects languages
# ✅ Transcribes with speakers
# ✅ Saves multiple formats
# ✅ Archives originals
# ✅ Sends notifications

# Evening: Find all transcripts ready in transcripts/
```

## 🤝 Contributing

Found a bug or have a feature request? 
- Check existing issues
- Create detailed bug reports
- Share your use cases

## 📄 License

This project is open source. Feel free to modify and adapt for your needs.

---

<div align="center">

**Made with ❤️ for seamless audio transcription**

[⬆️ Back to Top](#️-whisperx-automated-transcription-system)

</div>
