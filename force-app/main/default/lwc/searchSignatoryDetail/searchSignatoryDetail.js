import { LightningElement, track, api } from 'lwc';
import searchSignatories from '@salesforce/apex/DocGenController.searchSignatories';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

const DEBOUNCE_MS = 300;

export default class SearchSignatoryDetail extends LightningElement {
    @api cardTitle = 'Select Signatory';

    searchKey = '';
    @track signatoryList = [];
    @track selectedSignatory;
    isLoading = false;
    showResults = false;
    _debounceTimer;
    _requestId = 0;

    @api
    getSelectedSignatory() {
        return this.selectedSignatory ? { ...this.selectedSignatory } : null;
    }

    @api
    clear() { this.handleClear(); }

    handleSearch(event) {
        this.searchKey = event.target.value;
        clearTimeout(this._debounceTimer);
        if (this.searchKey.length < 2) {
            this._requestId++;
            this.signatoryList = [];
            this.showResults = false;
            return;
        }
        this._debounceTimer = setTimeout(() => this.fetchSignatories(), DEBOUNCE_MS);
    }

    async fetchSignatories() {
        const current = ++this._requestId;
        this.isLoading = true;
        try {
            const result = await searchSignatories({ searchKey: this.searchKey });
            if (current !== this._requestId) return;
            this.signatoryList = result;
            this.showResults = true;
        } catch (error) {
            this.showToast('Error', error?.body?.message || 'Unable to search signatories', 'error');
        } finally {
            if (current === this._requestId) this.isLoading = false;
        }
    }

    handleSelect(event) {
        const found = this.signatoryList.find(s => s.Id === event.currentTarget.dataset.id);
        if (!found) return;

        this.selectedSignatory = { ...found };
        this.showResults = false;
        this.searchKey = found.Name;

        this.dispatchEvent(new CustomEvent('signatoryselect', {
            detail: {
                signatoryId: found.Id,
                signatoryName: found.Name,
                signatoryTitle: found.Title,
                signatoryRole: found.UserRole ? found.UserRole.Name : '',
                signatoryEmail: found.Email
            }
        }));
    }

    handleClear() {
        clearTimeout(this._debounceTimer);
        this._requestId++;
        this.selectedSignatory = null;
        this.searchKey = '';
        this.signatoryList = [];
        this.showResults = false;
        this.isLoading = false;
        this.dispatchEvent(new CustomEvent('signatoryclear'));
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    disconnectedCallback() { clearTimeout(this._debounceTimer); }
}