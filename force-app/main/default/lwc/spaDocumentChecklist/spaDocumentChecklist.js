import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getFileViewUrl from '@salesforce/apex/SharePointDocumentManagerController.getFileViewUrl';

const FILTERS = [
    { value: 'all', label: 'All' },
    { value: 'remaining', label: 'To upload' },
    { value: 'uploaded', label: 'Uploaded' }
];

/**
 * One applicant's SPA document checklist (SW 18/19), drawn like the SharePoint Document Manager on the Opportunity:
 * each document of the applicant's list with whether it is uploaded, still to come, returned by Customer Service or
 * optional, its files, and an Upload button. The parent does the upload: it gets an "upload" event with the
 * document and the chosen files, and passes the refreshed items back in.
 */
export default class SpaDocumentChecklist extends LightningElement {
    @api heading = 'SPA Documents';
    @api items = [];
    @api disabled = false;
    @api disabledReason;
    @api problem;
    @api uploadingName;
    @api uploadError;
    @api uploadProgress = 0;
    @api maxSizeLabel;

    expanded = new Set();
    filter = 'all';
    pendingType;

    // ------------------------------------------------------------ summary

    // Required "slots": every mandatory document, and each either-of group once (NIC or Passport)
    get requirement() {
        const slots = new Map();
        (this.items || []).forEach((i) => {
            if (i.mandatory) slots.set(`m:${i.name}`, i.present === true);
            else if (i.oneOfLabel) slots.set(`g:${i.oneOfLabel}`, i.oneOfMet === true);
        });
        const total = slots.size;
        const done = [...slots.values()].filter(Boolean).length;
        return { total, done, remaining: total - done };
    }
    get hasItems() { return (this.items || []).length > 0; }
    get summaryText() {
        const { total, done, remaining } = this.requirement;
        if (!total) return 'No document on this list is required.';
        return remaining === 0
            ? `All ${total} required documents are uploaded.`
            : `${done} of ${total} required uploaded · ${remaining} still to upload`;
    }
    get progressStyle() {
        const { total, done } = this.requirement;
        return `width: ${total ? Math.round((done / total) * 100) : 100}%`;
    }
    get footnote() {
        return `PDF, JPG, JPEG or PNG${this.maxSizeLabel ? ' · up to ' + this.maxSizeLabel + ' each' : ''} · saved to the customer's My Documents in SharePoint`;
    }
    get isComplete() { return this.requirement.remaining === 0; }
    get progressClass() { return this.isComplete ? 'bar-fill bar-fill_done' : 'bar-fill'; }

    get filters() {
        return FILTERS.map((f) => ({
            ...f,
            cls: f.value === this.filter ? 'chip chip_on' : 'chip',
            pressed: f.value === this.filter ? 'true' : 'false'
        }));
    }
    handleFilter(event) {
        this.filter = event.currentTarget.dataset.value;
    }

    // ------------------------------------------------------------ rows

    get rows() {
        return (this.items || [])
            .map((i, index) => this.row(i, index))
            .filter((r) => this.filter === 'all'
                || (this.filter === 'uploaded' && r.present)
                || (this.filter === 'remaining' && r.needed));
    }
    get showNoRows() { return this.hasItems && this.rows.length === 0; }
    get noRowsText() {
        return this.filter === 'uploaded' ? 'Nothing uploaded yet.' : 'Nothing left to upload.';
    }

    row(i, index) {
        const present = i.present === true;
        const groupMet = !!i.oneOfLabel && i.oneOfMet === true;
        const required = i.mandatory === true || (!!i.oneOfLabel && !groupMet);
        let status;
        let statusClass;
        if (present) {
            status = 'Uploaded'; statusClass = 'status status_ok';
        } else if (i.returned) {
            status = 'Returned - upload again'; statusClass = 'status status_returned';
        } else if (required) {
            status = 'To upload'; statusClass = 'status status_missing';
        } else if (groupMet) {
            status = 'Not needed'; statusClass = 'status status_muted';
        } else {
            status = 'Optional'; statusClass = 'status status_muted';
        }
        const files = (i.files || []).map((f) => ({
            id: f.id,
            name: f.name,
            uploadedOn: f.uploadedOn,
            returned: f.returned === true,
            returnNote: f.returned ? `Returned by Customer Service${f.returnReason ? ': ' + f.returnReason : ''}` : null,
            itemClass: f.returned ? 'file-item file-item_returned' : 'file-item'
        }));
        const live = files.filter((f) => !f.returned).length;
        const open = this.expanded.has(i.name);
        const uploading = this.uploadingName === i.name;
        const blocked = this.disabled || !!this.uploadingName;
        return {
            key: i.key || i.name,
            name: i.name,
            present,
            needed: !present && (required || i.returned === true),
            tag: i.mandatory ? 'Required' : i.oneOfLabel ? `One of: ${i.oneOfLabel}` : null,
            tagClass: i.mandatory ? 'tag tag_required' : 'tag tag_oneof',
            status,
            statusClass,
            files,
            hasFiles: files.length > 0,
            countLabel: live === 1 ? '1 file' : `${live} files`,
            hasLive: live > 0,
            expanded: open,
            ariaExpanded: open ? 'true' : 'false',
            chevronClass: open ? 'chevron chevron_open' : 'chevron',
            folderIcon: present ? 'doctype:folder' : 'utility:open_folder',
            rowClass: ['doc-row', index % 2 ? 'doc-row_alt' : '', open ? 'doc-row_open' : '',
                uploading ? 'doc-row_uploading' : '', !present && required ? 'doc-row_needed' : ''].join(' ').trim(),
            uploading,
            progressStyle: `width: ${Math.max(3, Number(this.uploadProgress) || 0)}%`,
            progressText: `Uploading to the customer's My Documents... ${Number(this.uploadProgress) || 0}%`,
            uploadLabel: uploading ? 'Uploading...' : present ? 'Add more' : 'Upload',
            uploadClass: present ? 'upload-button upload-button_done' : 'upload-button',
            uploadDisabled: blocked,
            uploadTitle: this.disabled ? (this.disabledReason || 'Upload is not available') : `Upload ${i.name}`
        };
    }

    handleToggle(event) {
        const name = event.currentTarget.dataset.name;
        const next = new Set(this.expanded);
        if (next.has(name)) next.delete(name);
        else next.add(name);
        this.expanded = next;
    }

    // ------------------------------------------------------------ upload

    handleUploadClick(event) {
        if (this.disabled || this.uploadingName) return;
        this.pendingType = event.currentTarget.dataset.name;
        const input = this.template.querySelector('.file-input');
        if (input) {
            input.value = '';
            input.click();
        }
    }

    handleFilesSelected(event) {
        const files = Array.from(event.target.files || []);
        event.target.value = '';
        const documentType = this.pendingType;
        this.pendingType = undefined;
        if (!documentType || !files.length) return;
        // the files show under the document once they are in
        this.expanded = new Set([...this.expanded, documentType]);
        this.dispatchEvent(new CustomEvent('upload', { detail: { documentType, files } }));
    }

    // SharePoint's viewer page is asked for on the click: it is good for a few minutes only
    async handleOpenFile(event) {
        const fileId = event.currentTarget.dataset.id;
        if (!fileId) return;
        event.preventDefault();
        const tab = window.open('', '_blank');
        try {
            const url = await getFileViewUrl({ fileId });
            if (!url) throw new Error('No address came back for this file.');
            if (tab) tab.location.href = url;
            else window.open(url, '_blank');
        } catch (error) {
            if (tab) tab.close();
            const message = error?.body?.message || error?.message || 'The file could not be opened.';
            this.dispatchEvent(new ShowToastEvent({ title: 'File not opened', message, variant: 'error' }));
        }
    }
}