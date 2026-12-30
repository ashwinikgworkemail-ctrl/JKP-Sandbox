/**
 * What the DLP schedule runs (DlpScheduler reaches it by name, so this class and everything it calls
 * can be redeployed while the jobs stay scheduled).
 *
 *   slaWatch   every 15 minutes - the severity SLA escalations (BRD QC 16)
 *   reminders  every morning    - the DLP expiry reminders (BRD QC 20)
 */
public without sharing class DlpJobs implements System.Callable {

    public static final String SLA_WATCH = 'slaWatch';
    public static final String REMINDERS = 'reminders';

    public Object call(String action, Map<String, Object> args) {
        if (action == SLA_WATCH) {
            return Case_DlpIssue.runSlaWatch();
        }
        if (action == REMINDERS) {
            return Database.executeBatch(new DlpReminderRun(), 50);
        }
        throw new IllegalArgumentException('DlpJobs does not know "' + action + '"');
    }
}