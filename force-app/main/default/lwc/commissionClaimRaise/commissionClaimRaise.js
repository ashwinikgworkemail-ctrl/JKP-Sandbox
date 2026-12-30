import { LightningElement, api, wire } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import raiseClaims from '@salesforce/apex/CommissionClaimService.raiseFor';
import CURRENT_USER from '@salesforce/user/Id';

import NAME from '@salesforce/schema/Commission_Claim__c.Name';
import LABEL from '@salesforce/schema/Commission_Claim__c.Designation_Label__c';
import STATUS from '@salesforce/schema/Commission_Claim__c.Claim_Status__c';
import AMOUNT from '@salesforce/schema/Commission_Claim__c.Expected_Commission__c';
import CLAIMANT from '@salesforce/schema/Commission_Claim__c.Claimant__c';

// The wording lives here, never in Custom Labels.
const TEXT = {
    heading: 'Send this claim to Finance',
    explain: 'Raising the claim tells Finance the money is owed and asks for it to be paid. '
        + 'You cannot undo this yourself.',
    alreadyRaised: 'This claim has already been raised. It is {0}.',
    cancel: 'Cancel',
    confirm: 'Raise the claim',
    working: 'Raising...',
    done: 'Claim raised',
    doneDetail: 'It is now waiting for Finance to approve it.',
    failed: 'The claim was not raised',
    unknown: 'Something went wrong and the claim was not raised. '
        + 'Tell your administrator what you were doing when this happened.',
    amountLine: '{0} owed for {1}',
    onBehalfLabel: 'Why are you claiming this for somebody else?',
    onBehalfHelp: 'This commission is owed to another person. Finance may claim it for them, '
        + 'and the reason is kept on the claim.'
};

const FIELDS = [NAME, LABEL, STATUS, AMOUNT, CLAIMANT];

export default class CommissionClaimRaise extends LightningElement {
    @api recordId;
    busy = false;
    record;
    onBehalfReason = '';

    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    wiredRecord({ data }) {
        if (data) {
            this.record = data;
        }
    }

    get text() {
        return TEXT;
    }

    get status() {
        return this.record ? getFieldValue(this.record, STATUS) : null;
    }

    get isEligible() {
        return this.status === 'Eligible';
    }

    get alreadyRaised() {
        return this.record && !this.isEligible
            ? TEXT.alreadyRaised.replace('{0}', this.status)
            : null;
    }

    get summary() {
        if (!this.record) {
            return null;
        }
        const amount = getFieldValue(this.record, AMOUNT);
        const who = getFieldValue(this.record, LABEL);
        if (amount === null || amount === undefined || !who) {
            return null;
        }
        const money = new Intl.NumberFormat('en-LK', {
            style: 'currency', currency: 'LKR', minimumFractionDigits: 2
        }).format(amount);
        return TEXT.amountLine.replace('{0}', money).replace('{1}', who);
    }

    /** A claim owed to somebody else, or to an account, needs a reason before Finance may raise it. */
    get needsReason() {
        if (!this.record) {
            return false;
        }
        return getFieldValue(this.record, CLAIMANT) !== CURRENT_USER;
    }

    get confirmDisabled() {
        return this.busy || (this.needsReason && !this.onBehalfReason.trim());
    }

    handleReason(event) {
        this.onBehalfReason = event.target.value;
    }

    get confirmLabel() {
        return this.busy ? TEXT.working : TEXT.confirm;
    }

    close() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    async handleConfirm() {
        this.busy = true;
        try {
            const result = await raiseClaims({
                claimIds: [this.recordId],
                onBehalfReason: this.needsReason ? this.onBehalfReason : null
            });
            if (result.raised > 0) {
                this.toast(TEXT.done, TEXT.doneDetail, 'success');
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
            (error && error.message);
        return found && found !== TEXT.failed ? found : TEXT.unknown;
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}