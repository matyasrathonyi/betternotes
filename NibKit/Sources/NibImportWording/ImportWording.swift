/// Every user-facing text of the notebook import (its screens, the onboarding's import path, help and errors) and the
/// names its log lines and queues use, in one place. English literals: Betternotes has no localisation yet.
public enum ImportWording {
    // MARK: Entry points

    /// The import's title: library menu row, Settings row and page, the import sheet, the empty library's button.
    public static let importTitle = "Import Notebooks"
    /// The quiet capsule on the onboarding's intro pages.
    public static let comingFrom = "Have a notes backup?"
    /// The onboarding start page's second button.
    public static let bringNotes = "Bring my notes from a backup"
    /// The help guide's start row on iPad.
    public static let helpStartRow = "Have a notes backup? Import Notebooks in Settings > Storage brings your notebooks over."
    /// The title of the system's banner for an import that runs in the background.
    public static let backgroundTaskTitle = "Importing Notebooks"

    // MARK: Import page

    /// The folder an import into a library that already holds documents goes into by default.
    public static let defaultFolder = "Imported"
    /// How to bring notebooks in, one row each.
    public static let backupSteps = [
        "Choose a backup file or a folder of notebooks.",
    ]
    public static let backupStepsHeader = "Backup"
    /// Under the steps; nil leaves the footer empty.
    public static let backupStepsFooter: String? = nil
    /// Under the destination picker.
    public static let destinationFooter = "Folders in the backup become folders inside it. Notebooks imported before are skipped; changed ones are added as a new copy."
    /// Under Choose Backup File and Choose Folder.
    public static let chooseFooter = "You can also choose single notebooks or a folder."
    /// Under the report's counts.
    public static let reportFooter = "Locked notebooks can be missing from a backup. Unlock them, back up again and import: notebooks already in Betternotes are skipped."

    // MARK: Errors

    /// A backup handed to the library's own Import instead of the import page.
    public static let useImportPage = "To import a notes backup, use Settings > Import Notebooks."
    /// Files shared while an import runs.
    public static let alreadyRunning = "An import is already running. Import these files when it has finished."
    /// The onboarding guide was handed a file that is not a backup.
    public static let wrongFile = "That file is not a backup Betternotes can read."
    /// An onboarding import that stopped before any notebook came over.
    public static let unreadableBackup = "Betternotes could not read that backup. Try making it again."

    // MARK: Onboarding guide

    public static let guideTitle = "Bring your notes from a backup"
    /// The guide's body (one line: choose the file).
    public static let guideStandardBody = "Choose the backup file and your notebooks come over."
    public static let guideFollowAlongBody = "Choose the backup file and your notebooks come over."
    public static let guideNoPictureInPictureBody = "Choose the backup file and your notebooks come over."
    /// VoiceOver for the guide's card.
    public static let guideAwayLabel = "The steps play in a small window."
    public static let guideVideoLabel = "Video of the steps. The same steps are listed as text."

    // MARK: Import summary

    public static let summaryNothingRead = "Betternotes found nothing it could read in that backup. Make it again and choose the new file."
    public static let summaryLockedDetail = "Unlock them, back up again and import: notebooks already here are skipped."
    public static let summaryNotInBackupTitle = "Not in a backup"
    /// The pens section's line after its pens were added to Saved Styles.
    public static let pensAddedNote = "Added to Saved Styles in the pen options. Betternotes found these pens in your notes."
    /// The pens section's line before.
    public static let pensFoundNote = "Betternotes found these pens in your notes."
    /// A refused notebook in the summary's sample report (debug scenes).
    public static let sampleNewerVersion = "It was made by a newer version of its app. Update Betternotes and import it again."

    // MARK: Names in logs and queues

    public enum Log {
        /// First words of the import's log lines.
        public static let prefix = "import"
        /// The import's file queue.
        public static let queueLabel = "nib.import"
        /// Lines printed for measurement runs (`-NibLibraryImportExit`).
        public static let metricsLine = "IMPORT-METRICS"
        public static let exitLine = "IMPORT-EXIT"
    }
}
