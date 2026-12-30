/**
 * The scheduled entry of the DLP lane. It names its work instead of calling it, so only this small
 * class is held by the schedule: DlpJobs and the engine behind it stay free to deploy.
 *
 * Scheduled as (anonymous Apex, once per org):
 *   System.schedule('DLP SLA Watch :00', '0 0 * * * ?',  new DlpScheduler('slaWatch'));   // and :15, :30, :45
 *   System.schedule('DLP Expiry Reminders', '0 0 7 * * ?', new DlpScheduler('reminders'));
 */
public without sharing class DlpScheduler implements Schedulable {

    private final String action;

    public DlpScheduler(String action) {
        this.action = action;
    }

    public void execute(SchedulableContext context) {
        System.Callable jobs = (System.Callable) Type.forName('DlpJobs').newInstance();
        jobs.call(action, null);
    }
}