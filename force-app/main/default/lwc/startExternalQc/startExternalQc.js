import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { RefreshEvent } from 'lightning/refresh';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import getStartInfo from '@salesforce/apex/ExternalQcStartController.getStartInfo';
import startExternalQc from '@salesforce/apex/ExternalQcStartController.startExternalQc';

/**
 * Start External QC on a booking at Tranche Payment. The checks live in ExternalQcStartController;
 * this screen shows their answer - the reason it cannot start (for example "Internal QC is pending
 * for this unit."), or the QC Request it will continue. The DLP dates are the unit's, entered when
 * Internal QC was completed; they are shown here, never asked.
 */
export default class StartExternalQc extends LightningElement {
    _recordId;
    info;
    loadError;
    isLoading = true;
    isSaving = false;

    // A quick action receives its record Id after the component is created, so load on arrival.
    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        const first = !this._recordId && value;
        this._recordId = value;
        if (first) {
            this.load();
        }
    }

    async load() {
        this.isLoading = true;
        try {
            this.info = await getStartInfo({ opportunityId: this._recordId });
        } catch (error) {
            this.loadError = this.reduce(error);
        } finally {
            this.isLoading = false;
        }
    }

    get canStart() {
        return !this.isLoading && this.info && this.info.canStart === true;
    }

    get errorMessage() {
        if (this.isLoading) {
            return null;
        }
        if (this.loadError) {
            return this.loadError;
        }
        return this.info && !this.info.canStart ? this.info.message : null;
    }

    get errorDetail() {
        return this.info && !this.info.canStart ? this.info.detail : null;
    }

    get showFacts() {
        return this.info && this.info.unitName;
    }

    get startDisabled() {
        return this.isSaving;
    }

    handleClose() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    async handleStart() {
        this.isSaving = true;
        try {
            const message = await startExternalQc({ opportunityId: this._recordId });
            this.dispatchEvent(new ShowToastEvent({
                title: 'External QC started',
                message,
                variant: 'success'
            }));
            await notifyRecordUpdateAvailable([{ recordId: this._recordId }]);
            this.dispatchEvent(new RefreshEvent());
            this.dispatchEvent(new CloseActionScreenEvent());
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title: 'External QC was not started',
                message: this.reduce(error),
                variant: 'error'
            }));
        } finally {
            this.isSaving = false;
        }
    }

    reduce(error) {
        return error?.body?.message || error?.message || 'Something went wrong. Please try again.';
    }
}