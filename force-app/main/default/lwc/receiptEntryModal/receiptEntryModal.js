import { api } from 'lwc';
import LightningModal from 'lightning/modal';
import createReceipt from '@salesforce/apex/DepositOverdueController.createReceipt';

/** The receipt form (c/receiptEntryForm) in a dialog, for a booking. Closes with 'saved' once the receipt exists. */
export default class ReceiptEntryModal extends LightningModal {
    @api opportunityId;
    /** The amount to offer: what is still due on the instalment. */
    @api amount;
    /** What that amount is, for the Remarks prompt. */
    @api dueLabel = 'amount due on this instalment';

    isSaving = false;
    errorMessage;

    handleCancel() {
        this.close();
    }

    async handleSave() {
        const form = this.template.querySelector('c-receipt-entry-form');
        this.errorMessage = undefined;
        if (!form || !form.validate()) {
            this.errorMessage = 'Fill in the receipt details marked required, and tick the confirmation.';
            return;
        }
        this.isSaving = true;
        try {
            await createReceipt({ opportunityId: this.opportunityId, ...form.receipt });
            this.close('saved');
        } catch (error) {
            this.errorMessage = error?.body?.message || error?.message || 'The receipt could not be saved.';
        } finally {
            this.isSaving = false;
        }
    }
}