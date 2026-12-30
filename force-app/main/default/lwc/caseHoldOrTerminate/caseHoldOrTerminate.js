import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { RefreshEvent } from 'lightning/refresh';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import handleTerminationAction from '@salesforce/apex/Case_DeedOfCancellation.handleTerminationAction';

export default class CaseHoldOrTerminate extends LightningElement {
    @api recordId;
    @track selectedAction = 'HOLD';
    @track holdReason = '';
    isLoading = false;

    actionOptions = [
        { label: 'Hold Notice (Grant 30 Days Extension)', value: 'HOLD' },
        { label: 'Send Letter of Termination (Close Case & Cancel)', value: 'SEND' }
    ];

    get isHoldSelected() { return this.selectedAction === 'HOLD'; }
    handleActionChange(e) { this.selectedAction = e.detail.value; }
    handleReasonChange(e) { this.holdReason = e.target.value; }
    handleCancel() { this.dispatchEvent(new CloseActionScreenEvent()); }

    async handleExecute() {
        if (this.selectedAction === 'HOLD' && !this.holdReason) {
            this.showToast('Required', 'Please enter a reason for the 30-day hold extension.', 'error');
            return;
        }

        if (this.selectedAction === 'SEND') {
            if (!confirm('Are you sure you want to issue the final Letter of Termination? This will close this Case and initiate Sale Order Cancellation.')) {
                return;
            }
        }

        this.isLoading = true;
        try {
            const result = await handleTerminationAction({
                recordId: this.recordId,
                caseId: this.recordId,
                actionType: this.selectedAction,
                holdReason: this.holdReason
            });

            this.showToast('Success', result, 'success');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.dispatchEvent(new RefreshEvent());
            this.dispatchEvent(new CloseActionScreenEvent());
        } catch (error) {
            this.showToast('Error', error?.body?.message || error?.message, 'error');
        } finally {
            this.isLoading = false;
        }
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}