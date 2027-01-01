import Foundation

enum AccessibilityIdentifiers {
    enum Onboarding {
        static let screen = "FirstLaunchOnboardingScreen"
        static let pageTitle = "FirstLaunchOnboardingPageTitle"
        static let nextButton = "FirstLaunchOnboardingNextButton"
        static let finishButton = "FirstLaunchOnboardingFinishButton"
        static let allowMicrophoneButton = "FirstLaunchOnboardingAllowMicrophoneButton"
        static let skipMicrophoneButton = "FirstLaunchOnboardingSkipMicrophoneButton"
    }

    enum Navigation {
        static let settingsButton = "SettingsButton"
    }

    enum Library {
        static let noteList = "NoteLibraryList"
        static let noteRow = "VoiceNoteRow"
        static let emptyState = "EmptyLibraryCard"
        static let syncStatusBanner = "SyncStatusBanner"
        static let transcriptionQueueActive = "TranscriptionQueueActive"
        static let transcriptionQueueWaiting = "TranscriptionQueueWaiting"
        static let recordingControls = "RecordingControls"
        static let recordingModelPickerButton = "RecordingModelPickerButton"
        static let recordButton = "RecordButton"
        static let pauseRecordingButton = "PauseRecordingButton"
        static let stopRecordingButton = "StopRecordingButton"
        static let recordingTimerButton = "RecordingTimerButton"
        static let recordingStopStatus = "RecordingStopStatus"
        static let extendRecordingButton = "ExtendRecordingButton"
        static let recordingLanguageStatus = "RecordingLanguageStatus"
        static let silentInputNotice = "SilentInputNotice"
        static let switchToAutoDetectButton = "SwitchToAutoDetectButton"
        static let recordingTimerMinutes = "RecordingTimerMinutes"
        static let recordingTimerSetButton = "RecordingTimerSetButton"
        static let detailPlaceholder = "DetailPlaceholder"
        static let folderBar = "NoteFolderBar"
        static let folderBarItem = "NoteFolderBarItem"
        static let emptyFilterState = "EmptyFilterCard"
    }

    enum Detail {
        static let screen = "NoteDetailScreen"
        static let searchMatchBar = "SearchMatchBar"
        static let title = "NoteDetailTitle"
        static let metadata = "NoteDetailMetadata"
        static let editButton = "NoteDetailEditButton"
        static let moreMenu = "NoteMoreMenu"
        static let editTextButton = "EditTranscriptButton"
        static let doneEditingButton = "DoneEditingTranscriptButton"
        static let transcriptEditor = "TranscriptEditor"
        static let audioPlayerCard = "AudioPlayerCard"
        static let pinnedPlayerCard = "PinnedPlayerCard"
        static let playButton = "PlayButton"
        static let playbackRateButton = "PlaybackRateButton"
        static let transcriptionCard = "TranscriptionCard"
        static let computeTelemetryCard = "ComputeTelemetryCard"
        static let transcriptionBody = "TranscriptionBody"
        static let copyTranscriptionButton = "CopyTranscriptionButton"
        static let shareTranscriptionButton = "ShareTranscriptionButton"
        static let transcribeButton = "TranscribeButton"
        static let retranscribeButton = "RetranscribeButton"
        static let takeOverTranscriptionButton = "TakeOverTranscriptionButton"
        static let transcribeNowButton = "TranscribeNowButton"
        static let cancelTranscriptionButton = "CancelTranscriptionButton"
    }

    enum Settings {
        static let screen = "SettingsScreen"
        static let doneButton = "SettingsDoneButton"
        static let activeModelCard = "ActiveModelCard"
        static let appearanceSection = "AppearanceSettingsSection"
        static let mainScreenStyleCards = "MainScreenStyleCards"
        static let mainScreenStyleList = "MainScreenStyleList"
        static let languageSection = "LanguageSettingsSection"
        static let aboutSection = "AboutSettingsSection"
        static let speechLanguagePicker = "SpeechLanguagePicker"
        static let chineseScriptPicker = "ChineseScriptPicker"
        static let acknowledgementsLink = "AcknowledgementsLink"
    }
}
