import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import createCancellationCase from '@salesforce/apex/OpportunitySalesOrderCancellation.createCancellationCase';

export default class CancelSaleOrderQuickAction extends NavigationMixin(LightningElement) {
    @api recordId;
    isLoading = false;

    handleClose() {
        this.dispatchEvent(new CustomEvent('close'));
    }

    async handleConfirm() {
        this.isLoading = true;
        try {
            const newCaseId = await createCancellationCase({ opportunityId: this.recordId });

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: 'Sale Order Cancellation Case created successfully.',
                    variant: 'success'
                })
            );

            // Close Quick Action modal
            this.handleClose();

            // Navigate to newly created Case record
            this.navigateToRecord(newCaseId);

        } catch (error) {
            this.isLoading = false;
            let errorMsg = error.body ? error.body.message : error.message;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Error',
                    message: errorMsg,
                    variant: 'error',
                    mode: 'sticky'
                })
            );
        }
    }

    // Your exact navigation syntax
    navigateToRecord(caseId) {
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: {
                recordId: caseId,
                objectApiName: 'Case',
                actionName: 'view'
            }
        });
    }
}