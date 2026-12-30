import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { RefreshEvent } from 'lightning/refresh';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import ReceiptEntryModal from 'c/receiptEntryModal';
import NAME_FIELD from '@salesforce/schema/Opportunity.Name';
import PAYABLE_FIELD from '@salesforce/schema/Opportunity.Total_Payable__c';

/** Generate Receipt above the Payment Schedules of a booking: the receipt form, with what is payable now offered. */
export default class GenerateReceiptButton extends LightningElement {
    @api recordId;
    booking;
    loadFailed = false;

    @wire(getRecord, { recordId: '$recordId', fields: [NAME_FIELD], optionalFields: [PAYABLE_FIELD] })
    wiredBooking({ data, error }) {
        if (data) {
            this.booking = data;
        }
        this.loadFailed = !!error;
    }

    // The amount is only an offer, so a failed read still lets the receipt be entered
    get notReady() {
        return !this.booking && !this.loadFailed;
    }

    async handleClick() {
        const payable = this.booking ? getFieldValue(this.booking, PAYABLE_FIELD) : null;
        const result = await ReceiptEntryModal.open({
            size: 'medium',
            opportunityId: this.recordId,
            amount: payable > 0 ? payable : null,
            dueLabel: 'amount payable on this booking'
        });
        if (result === 'saved') {
            this.dispatchEvent(new ShowToastEvent({ title: 'Success', message: 'Receipt created.', variant: 'success' }));
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.dispatchEvent(new RefreshEvent());
        }
    }
}