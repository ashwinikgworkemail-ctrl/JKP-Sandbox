import { LightningElement, api, wire } from 'lwc';
import { getRecord } from 'lightning/uiRecordApi';
import load from '@salesforce/apex/DlpIssueController.load';

const WATCHED = ['Case.Status', 'Case.DLP_Severity__c', 'Case.DLP_Team__c', 'Case.DLP_Escalation_Count__c',
    'Case.LastModifiedDate'];

/**
 * The SLA panel on a DLP ticket (BRD QC 16): what the clock says now, and everything that happened on
 * the ticket. Read-only - the changes are made from Next Action. Reloads whenever the ticket changes.
 */
export default class DlpIssuePanel extends LightningElement {
    @api recordId;
    view;
    error;

    @wire(getRecord, { recordId: '$recordId', optionalFields: WATCHED })
    async changed({ data }) {
        if (data) {
            try {
                this.view = await load({ recordId: this.recordId });
                this.error = undefined;
            } catch (e) {
                this.error = e?.body?.message || e?.message || 'The SLA could not be read.';
            }
        }
    }

    get isDlp() {
        return !!this.view && this.view.isDlpLane;
    }
    get notTriaged() {
        return !!this.view && !this.view.severity;
    }
    get clockClass() {
        if (!this.view) return 'clock';
        if (this.view.overdue) return 'clock clock_bad';
        return this.view.clock === 'stopped' ? 'clock clock_good' : 'clock';
    }
    get outcome() {
        return this.view && this.view.slaOutcome ? this.view.slaOutcome : '--';
    }
    // The three steps of the lane (BRD QC 15-18) and where the ticket is
    get steps() {
        if (!this.view) return [];
        const status = this.view.status;
        const open = this.view.openStep;
        const closed = status === 'Issue Closed';
        const waiting = status === "Waiting for Customer's Acknowledgement";
        const defs = [
            { key: 'DLP Ticket Triage', label: 'Triage (DLP Manager)', done: !!this.view.severity && open !== 'DLP Ticket Triage' },
            { key: 'DLP Issue Resolution', label: 'Resolution (team, recorded by the DLP Manager)', done: waiting || closed },
            { key: 'DLP Customer Acknowledgement', label: "Customer's acknowledgement", done: closed }
        ];
        return defs.map((d) => {
            const current = d.key === open;
            let cls = 'step';
            if (d.done) cls += ' step_done';
            if (current) cls += ' step_current';
            const owner = current && this.view.openTaskOwner ? ` - with ${this.view.openTaskOwner}` : '';
            return { ...d, cls, text: d.label + owner, mark: d.done ? '✓' : current ? '●' : '○' };
        });
    }

    get timeline() {
        return (this.view && this.view.timeline) || [];
    }
    get hasTimeline() {
        return this.timeline.length > 0;
    }
    get closure() {
        if (!this.view || this.view.status !== 'Issue Closed') return null;
        return `${this.view.closureMethod || 'Closed'}${this.view.closedBy ? ' by ' + this.view.closedBy : ''}`
            + `${this.view.confirmationDate && this.view.confirmationDate !== '-' ? ' on ' + this.view.confirmationDate : ''}`;
    }
}