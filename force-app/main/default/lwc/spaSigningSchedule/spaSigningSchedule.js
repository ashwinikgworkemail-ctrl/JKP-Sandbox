import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import getSigning from '@salesforce/apex/SpaSigningSchedule.getSigning';
import schedule from '@salesforce/apex/SpaSigningSchedule.schedule';

/**
 * SW 26 - schedule or move the SPA signing: date, time, venue and the invitees (customer, CS, Sales, Legal).
 * Embedded in the Next Action screen for the Schedule SPA Signing task (embedded = true: the host saves and
 * completes the task), and on its own as the "SPA Signing" action for a later reschedule.
 */
export default class SpaSigningSchedule extends LightningElement {
    @api recordId;
    @api embedded = false;

    startAt;
    endAt;
    venue;
    notes;
    invitees = [];
    hasEvent = false;
    loading = true;
    saving = false;
    errorMessage;

    connectedCallback() {
        this.load();
    }

    async load() {
        this.loading = true;
        try {
            const s = await getSigning({ opportunityId: this.recordId });
            this.hasEvent = !!s.eventId;
            this.startAt = s.startAt;
            this.endAt = s.endAt;
            this.venue = s.venue;
            this.notes = s.notes;
            this.invitees = (s.invitees || []).map((i) => ({ ...i, key: i.role }));
        } catch (e) {
            this.errorMessage = this.messageOf(e);
        } finally {
            this.loading = false;
        }
    }

    get heading() {
        return this.hasEvent ? 'Reschedule the SPA Signing' : 'Schedule the SPA Signing';
    }
    get intro() {
        return this.hasEvent
            ? 'The signing is already scheduled. Changing it moves the same appointment and tells every invitee.'
            : 'The customer, Sales and Legal are invited. The customer is emailed from the CS address.';
    }
    get busy() {
        return this.loading || this.saving;
    }

    handleStart(event) {
        this.startAt = event.detail.value;
        if (this.startAt && (!this.endAt || new Date(this.endAt) <= new Date(this.startAt))) {
            this.endAt = new Date(new Date(this.startAt).getTime() + 60 * 60 * 1000).toISOString();
        }
    }
    handleEnd(event) {
        this.endAt = event.detail.value;
    }
    handleVenue(event) {
        this.venue = event.detail.value;
    }
    handleNotes(event) {
        this.notes = event.detail.value;
    }

    /** For the host screen: true when the date, time and venue are filled in. */
    @api
    validate() {
        const fields = [...this.template.querySelectorAll('lightning-input, lightning-textarea')];
        return fields.reduce((ok, f) => f.reportValidity() && ok, true);
    }

    /** For the host screen: what to save. */
    @api
    get values() {
        return { startAt: this.startAt, endAt: this.endAt, venue: this.venue, notes: this.notes };
    }

    async handleSave() {
        if (!this.validate()) {
            return;
        }
        this.saving = true;
        try {
            const customerNote = await schedule({ opportunityId: this.recordId, ...this.values });
            this.toast(this.hasEvent ? 'Signing moved' : 'Signing scheduled',
                customerNote || 'Every invitee has been told.', customerNote ? 'warning' : 'success');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.close();
        } catch (e) {
            this.toast('The signing could not be saved', this.messageOf(e), 'error');
        } finally {
            this.saving = false;
        }
    }

    handleCancel() {
        this.close();
    }

    close() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    messageOf(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Something went wrong.';
    }
}