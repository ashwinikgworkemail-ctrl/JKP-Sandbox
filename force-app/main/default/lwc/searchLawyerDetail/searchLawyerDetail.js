import { LightningElement, track, api } from 'lwc';
import searchLawyers from '@salesforce/apex/DocGenController.searchLawyers';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

const DEBOUNCE_MS = 300;

export default class SearchLawyerDetail extends LightningElement {

    @api cardTitle = 'Lawyer Details';
    @api previewButtonLabel = 'Preview Document';
    @api hideDetails = false;
    @api hidePreviewButton = false;

    searchKey = '';
    deedNumber = '';
    @track lawyerList = [];
    @track selectedLawyer;
    isLoading = false;
    showResults = false;
    _debounceTimer;
    _requestId = 0;

    @api
    getSelectedLawyer() {
        if (!this.selectedLawyer) return null;
        // includes the edited deed number
        return { ...this.selectedLawyer, Deed_Number__c: this.deedNumber.trim() };
    }

    @api
    validate() {
        if (!this.selectedLawyer) {
            this.showToast('Warning', 'Please select a lawyer first.', 'warning');
            return false;
        }
        // Remove this block if the deed number may be blank at generation time
        if (!this.deedNumber || !this.deedNumber.trim()) {
            this.showToast('Warning', 'Please enter the Deed Number.', 'warning');
            return false;
        }
        return true;
    }

    @api
    clear() {
        this.handleClear();
    }

    get showDetails() {
        return this.selectedLawyer && !this.hideDetails;
    }

    get showPreviewButton() {
        return !this.hidePreviewButton;
    }

    handleInputTap() {
        clearTimeout(this._debounceTimer);
        this.fetchLawyers();
    }

    handleSearch(event) {
        this.searchKey = event.target.value;
        clearTimeout(this._debounceTimer);

        if (this.searchKey.length == 0) {
            this.fetchLawyers();
            return;
        }
        this._debounceTimer = setTimeout(() => this.fetchLawyers(), DEBOUNCE_MS);
    }

    async fetchLawyers() {
        const currentRequest = ++this._requestId;
        this.isLoading = true;

        try {
            const result = await searchLawyers({ searchKey: this.searchKey });
            if (currentRequest !== this._requestId) return;

            this.lawyerList = result;
            this.showResults = true;
        } catch (error) {
            this.showToast('Error', error?.body?.message || 'Unable to search lawyers', 'error');
        } finally {
            if (currentRequest === this._requestId) {
                this.isLoading = false;
            }
        }
    }

    handleSelect(event) {
        const lawyerId = event.currentTarget.dataset.id;
        const found = this.lawyerList.find(l => l.Id === lawyerId);
        if (!found) return;

        this.selectedLawyer = { ...found };               // editable copy
        this.deedNumber = found.Deed_Number__c || '';
        this.showResults = false;
        this.searchKey = found.Name__c;

        this.dispatchEvent(new CustomEvent('lawyerselect', {
            detail: {
                lawyerId: this.selectedLawyer.Id,
                lawyer: this.getSelectedLawyer(),
                deedNumber: this.deedNumber.trim()
            }
        }));
    }

    handleDeedChange(event) {
        this.deedNumber = event.target.value;
    }

    handleClear() {
        clearTimeout(this._debounceTimer);
        this._requestId++;
        this.selectedLawyer = null;
        this.deedNumber = '';
        this.searchKey = '';
        this.lawyerList = [];
        this.showResults = false;
        this.isLoading = false;

        this.dispatchEvent(new CustomEvent('lawyerclear'));
    }

    handlePreview() {
        if (!this.validate()) return;

        this.dispatchEvent(new CustomEvent('previewdocument', {
            detail: {
                lawyerId: this.selectedLawyer.Id,
                lawyer: this.getSelectedLawyer(),
                deedNumber: this.deedNumber.trim()
            }
        }));
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    disconnectedCallback() {
        clearTimeout(this._debounceTimer);
    }
}