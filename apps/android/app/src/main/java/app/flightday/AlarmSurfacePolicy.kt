package app.flightday

/** No screen wake or direct background launch before SystemUI evaluates the alarm FSI. */
internal object AlarmSurfacePolicy {
    fun directLaunch(appVisible: Boolean, keyguardLocked: Boolean, interactive: Boolean) =
        appVisible && !keyguardLocked && interactive

    // Include launch time: snooze reuses the alarm ID but is a new presentation.
    fun occurrenceKey(id: String, launch: String) = "$id/$launch"

    fun dismiss(stopPlayback: () -> Unit, finishActivity: () -> Unit,
                removeTasks: () -> Unit, cancelNotification: () -> Unit) {
        try { stopPlayback() } finally {
            try { finishActivity() } finally {
                try { removeTasks() } finally { cancelNotification() }
            }
        }
    }
}
