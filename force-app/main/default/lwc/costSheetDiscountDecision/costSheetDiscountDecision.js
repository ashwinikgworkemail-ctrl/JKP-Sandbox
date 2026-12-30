import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import getDecision from '@salesforce/apex/CostSheetDiscountController.getDecision';
import decide from '@salesforce/apex/CostSheetDiscountController.decide';

/**
 * Cost sheet discount panel (BRD SW 05). Shows the discount and where it stands; the approver holding the
 * current level approves or rejects here. At level 2 and 3 a rejection must carry the discount they do approve:
 * it replaces the discount and goes back through the approval check.
 */
export default class CostSheetDiscountDecision extends LightningElement {
    @api recordId;
    decision;
    comments = '';
    counterAmount;
    showCounter = false;
    busy = false;

    connectedCallback() {
        this.load();
    }

    load() {
        return getDecision({ costSheetId: this.recordId })
            .then((d) => {
                this.decision = d;
            })
            .catch(() => {
                this.decision = undefined;
            });
    }

    get hasDiscount() {
        return this.decision && this.decision.discountType && Number(this.decision.discountAmount) > 0;
    }
    get amountText() {
        const d = this.decision;
        return (d.currencyCode ? d.currencyCode + ' ' : '') + Number(d.discountAmount || 0).toLocaleString(undefined,
            { minimumFractionDigits: 2, maximumFractionDigits: 2 });
    }
    get levelText() {
        const d = this.decision;
        if (d.discountType === 'Special') {
            return 'Approved Special Discount for this unit: no approval needed on the cost sheet.';
        }
        const parts = [];
        if (d.requiredLevels) {
            parts.push('Needs ' + d.requiredLevels + ' approval level(s)');
        }
        if (d.status === 'Pending' && d.level) {
            parts.push('waiting at level ' + d.level);
        }
        if (d.requestedAmount && Number(d.requestedAmount) !== Number(d.discountAmount)) {
            parts.push('asked for ' + Number(d.requestedAmount).toLocaleString(undefined, { minimumFractionDigits: 2 }));
        }
        return parts.join(', ');
    }
    get statusClass() {
        const s = this.decision && this.decision.status;
        return 'slds-badge slds-m-left_x-small' + (s === 'Approved' ? ' slds-theme_success' : s === 'Rejected' ? ' slds-theme_error' : '');
    }
    get counterLabel() {
        return 'Discount you approve (less than ' + this.amountText + ')';
    }

    handleComments(event) {
        this.comments = event.target.value;
    }
    handleCounter(event) {
        this.counterAmount = event.target.value === '' ? null : Number(event.target.value);
    }
    openCounter() {
        this.showCounter = true;
    }
    handleApprove() {
        this.submit(true);
    }
    handleReject() {
        if (this.showCounter && (this.counterAmount === null || this.counterAmount === undefined)) {
            this.toast('Error', 'Enter the discount you approve.', 'error');
            return;
        }
        this.submit(false);
    }

    submit(approve) {
        this.busy = true;
        decide({
            costSheetId: this.recordId,
            approve,
            counterAmount: approve ? null : this.counterAmount,
            comments: this.comments
        })
            .then(() => {
                this.toast('Success', approve ? 'Discount approved.' : 'Discount rejected.', 'success');
                this.showCounter = false;
                this.comments = '';
                notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
                return this.load();
            })
            .catch((error) => {
                this.toast('Error', (error && error.body && error.body.message) || 'The decision could not be saved.', 'error');
            })
            .finally(() => {
                this.busy = false;
            });
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}