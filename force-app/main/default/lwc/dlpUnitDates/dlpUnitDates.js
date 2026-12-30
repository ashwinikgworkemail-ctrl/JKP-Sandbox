import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import load from '@salesforce/apex/DlpUnitDatesController.load';
import save from '@salesforce/apex/DlpUnitDatesController.save';

/** 2027-01-03 -> 03/01/2027, as the other DLP screens show dates */
function shown(isoDate) {
    if (!isoDate) {
        return '';
    }
    const [year, month, day] = String(isoDate).split('-');
    return `${day}/${month}/${year}`;
}

/** "Change DLP Dates" on a unit: the QC team's override of the DLP window, with a reason (BRD QC 13.5). */
export default class DlpUnitDates extends LightningElement {
    _recordId;
    view;
    startDate;
    endDate;
    reason = '';
    error;
    isLoading = false;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        if (value) {
            this.refresh();
        }
    }

    async refresh() {
        this.isLoading = true;
        try {
            this.view = await load({ unitId: this._recordId });
            this.startDate = this.view.startDate;
            this.endDate = this.view.endDate;
        } catch (e) {
            this.error = this.messageOf(e);
        } finally {
            this.isLoading = false;
        }
    }

    get currentLine() {
        if (!this.view || this.view.firstTime) {
            return 'It has no DLP dates yet.';
        }
        return `Its DLP runs from ${shown(this.view.startDate)} to ${shown(this.view.endDate)}.`;
    }
    get hasBookings() {
        return !!this.view && this.view.bookings && this.view.bookings.length > 0;
    }
    get bookingsLine() {
        return this.hasBookings ? this.view.bookings.join(', ') : '';
    }
    get reasonRequired() {
        return !!this.view && !this.view.firstTime;
    }
    get reasonLabel() {
        return this.reasonRequired ? 'Reason for the change' : 'Note (optional)';
    }
    get canSave() {
        return !!this.view && this.view.canChange;
    }

    handleStart(event) {
        this.startDate = event.target.value;
    }
    handleEnd(event) {
        this.endDate = event.target.value;
    }
    handleReason(event) {
        this.reason = event.target.value;
    }

    async handleSave() {
        this.error = undefined;
        const fields = [...this.template.querySelectorAll('lightning-input, lightning-textarea')];
        if (!fields.every((field) => field.reportValidity())) {
            return;
        }
        this.isLoading = true;
        try {
            await save({ unitId: this._recordId, startDate: this.startDate, endDate: this.endDate, reason: this.reason });
            await notifyRecordUpdateAvailable([{ recordId: this._recordId }]);
            this.dispatchEvent(new ShowToastEvent({ title: 'DLP dates saved',
                message: `The DLP of this unit now runs from ${shown(this.startDate)} to ${shown(this.endDate)}.`,
                variant: 'success' }));
            this.close();
        } catch (e) {
            this.error = this.messageOf(e);
        } finally {
            this.isLoading = false;
        }
    }

    close() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    messageOf(e) {
        const message = (e && e.body && e.body.message) || (e && e.message) || 'Something went wrong.';
        // A profile outside the QC team and the CS Manager cannot run this screen at all
        return /do not have access to the Apex class/i.test(message)
            ? 'Only the QC team or the CS Manager can change a unit\'s DLP dates.'
            : message;
    }
}