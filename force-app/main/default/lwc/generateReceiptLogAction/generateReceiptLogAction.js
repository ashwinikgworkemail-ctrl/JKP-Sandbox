import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import ReceiptEntryModal from 'c/receiptEntryModal';
import BOOKING_FIELD from '@salesforce/schema/Payment_Schedule__c.Opportunity__c';
import DUE_FIELD from '@salesforce/schema/Payment_Schedule__c.Total_Due_Amounts__c';

/** Generate Receipt on an instalment: the receipt form for its booking, with the amount still due offered. */
export default class GenerateReceiptLogAction extends LightningElement {
    @api recordId;
    schedule;
    waiting;

    @wire(getRecord, { recordId: '$recordId', fields: [BOOKING_FIELD], optionalFields: [DUE_FIELD] })
    wiredSchedule({ data, error }) {
        if (data) {
            this.schedule = data;
        }
        if (this.waiting && (data || error)) {
            this.waiting(data);
            this.waiting = undefined;
        }
    }

    @api async invoke() {
        // The button can be clicked before the instalment has loaded
        const schedule = this.schedule || (await new Promise((resolve) => { this.waiting = resolve; }));
        const opportunityId = schedule && getFieldValue(schedule, BOOKING_FIELD);
        if (!opportunityId) {
            this.toast('Error', 'This instalment has no booking to record a receipt on.', 'error');
            return;
        }
        const due = getFieldValue(schedule, DUE_FIELD);
        const result = await ReceiptEntryModal.open({ size: 'medium', opportunityId, amount: due > 0 ? due : null });
        if (result === 'saved') {
            this.toast('Success', 'Receipt created.', 'success');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }, { recordId: opportunityId }]);
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}