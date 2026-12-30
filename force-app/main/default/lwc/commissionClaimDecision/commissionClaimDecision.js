import { LightningElement, api, wire } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import approve from '@salesforce/apex/CommissionApprovalService.approve';
import reject from '@salesforce/apex/CommissionApprovalService.reject';
import release from '@salesforce/apex/CommissionApprovalService.release';

import NAME from '@salesforce/schema/Commission_Claim__c.Name';
import LABEL from '@salesforce/schema/Commission_Claim__c.Designation_Label__c';
import STATUS from '@salesforce/schema/Commission_Claim__c.Claim_Status__c';
import AMOUNT from '@salesforce/schema/Commission_Claim__c.Expected_Commission__c';
import APPROVED from '@salesforce/schema/Commission_Claim__c.Approved_Amount__c';

// All wording lives here, never in Custom Labels.
const TEXT = {
    decideHeading: 'Approve or send back',
    releaseHeading: 'Record the payment',
    owed: '{0} owed to {1}',
    amountLabel: 'Amount to approve',
    amountHelp: 'Change this only if Finance is passing a different amount from the one claimed.',
    reasonLabel: 'Reason for sending it back',
    reasonHelp: 'The payee is shown this, and the claim goes back to them to claim again.',
    referenceLabel: 'Payment reference',
    referenceHelp: 'The bank or voucher reference. A payout is never released without one.',
    paidOnLabel: 'Paid on',
    nothingToDo: 'Nothing to do here. This claim is {0}.',
    cancel: 'Cancel',
    approve: 'Approve',
    reject: 'Send back',
    release: 'Mark as paid',
    working: 'Working...',
    okApprove: 'Claim approved',
    okReject: 'Sent back to the payee',
    okRelease: 'Payment recorded',
    failed: 'Nothing changed',
    unknown: 'Something went wrong and the claim was not changed. '
        + 'Tell your administrator what you were doing when this happened.'
};

const FIELDS = [NAME, LABEL, STATUS, AMOUNT, APPROVED];

export default class CommissionClaimDecision extends LightningElement {
    @api recordId;
    busy = false;
    record;
    reason = '';
    reference = '';
    paidOn = null;
    amount = null;

    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    wiredRecord({ data }) {
        if (data) {
            this.record = data;
            if (this.amount === null) {
                this.amount = getFieldValue(data, APPROVED) ?? getFieldValue(data, AMOUNT);
            }
        }
    }

    get text() {
        return TEXT;
    }

    get status() {
        return this.record ? getFieldValue(this.record, STATUS) : null;
    }

    get canDecide() {
        return this.status === 'Claimed';
    }

    get canRelease() {
        return this.status === 'Approved';
    }

    get idle() {
        return this.record && !this.canDecide && !this.canRelease;
    }

    get idleMessage() {
        return TEXT.nothingToDo.replace('{0}', this.status);
    }

    get heading() {
        return this.canRelease ? TEXT.releaseHeading : TEXT.decideHeading;
    }

    get owedLine() {
        if (!this.record) {
            return null;
        }
        const value = getFieldValue(this.record, APPROVED) ?? getFieldValue(this.record, AMOUNT);
        const who = getFieldValue(this.record, LABEL);
        if (value === null || value === undefined || !who) {
            return null;
        }
        const money = new Intl.NumberFormat('en-LK', {
            style: 'currency', currency: 'LKR', minimumFractionDigits: 2
        }).format(value);
        return TEXT.owed.replace('{0}', money).replace('{1}', who);
    }

    get rejectDisabled() {
        return this.busy || !this.reason.trim();
    }

    get releaseDisabled() {
        return this.busy || !this.reference.trim();
    }

    handleReason(event) { this.reason = event.target.value; }
    handleReference(event) { this.reference = event.target.value; }
    handlePaidOn(event) { this.paidOn = event.target.value; }
    handleAmount(event) {
        const raw = event.target.value;
        this.amount = raw === '' || raw === null ? null : Number(raw);
    }

    close() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    handleApprove() {
        this.run(() => approve({ claimIds: [this.recordId], approvedAmount: this.amount }), TEXT.okApprove);
    }

    handleReject() {
        this.run(() => reject({ claimIds: [this.recordId], reason: this.reason }), TEXT.okReject);
    }

    handleRelease() {
        this.run(
            () => release({ claimIds: [this.recordId], paymentReference: this.reference, paidOn: this.paidOn }),
            TEXT.okRelease
        );
    }

    async run(call, successTitle) {
        this.busy = true;
        try {
            const result = await call();
            if (result.done > 0) {
                this.toast(successTitle, result.summary, 'success');
            } else {
                this.toast(TEXT.failed, (result.problems && result.problems[0]) || result.summary, 'error');
            }
        } catch (error) {
            this.toast(TEXT.failed, this.messageOf(error), 'error');
        } finally {
            this.busy = false;
            this.close();
        }
    }

    messageOf(error) {
        const body = error && error.body;
        const found =
            (body && body.message) ||
            (Array.isArray(body) && body[0] && body[0].message) ||
            (body && body.pageErrors && body[0] && body.pageErrors[0].message) ||
            (error && error.message);
        // never repeat the title back as the explanation: that tells the reader nothing
        return found && found !== TEXT.failed ? found : TEXT.unknown;
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}