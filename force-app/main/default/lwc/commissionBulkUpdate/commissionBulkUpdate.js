import { LightningElement, api } from 'lwc';
import downloadTemplate from '@salesforce/apex/CommissionBulkUpdateController.downloadTemplate';
import readFile from '@salesforce/apex/CommissionBulkUpdateController.readFile';
import save from '@salesforce/apex/CommissionBulkUpdateController.save';

// The wording of this screen. Never Custom Labels.
const TEXT = {
    title: 'Pay approved claims in bulk',
    intro: 'Download every approved claim, record the payment reference against each one in the '
        + 'spreadsheet, then upload it. Nothing is saved until you have read what it will do.',
    step1: '1. Download the claims waiting to be paid',
    step2: '2. Upload the file you have filled in',
    step3: '3. Read it, then save',
    download: 'Download template',
    downloading: 'Preparing...',
    upload: 'Choose the filled-in file',
    reading: 'Reading the file...',
    saving: 'Saving...',
    saveOne: 'Save 1 claim',
    saveMany: 'Save {0} claims',
    nothingToSave: 'Nothing can be saved yet',
    readyLine: '{0} ready to save',
    problemLine: '{0} cannot be saved',
    savedLine: '{0} claims were paid.',
    howToFill: 'In the file, change Status from Approved to Payment Released and enter the Payment '
        + 'Reference. Leave Payment Date empty to use today.',
    colRef: 'Claim', colSale: 'Sale', colWho: 'Paid to', colAmount: 'Amount',
    colNow: 'Status now', colNew: 'Becomes', colPayRef: 'Payment reference',
    colDate: 'Paid on', colProblem: 'Problem',
    prev: 'Previous', next: 'Next', pageOf: 'Page {0} of {1}',
    onlyProblems: 'Show only rows with a problem',
    failed: 'Something went wrong. Nothing was saved.'
};

const PAGE_SIZE = 25;
const fill = (text, ...parts) => parts.reduce((s, p, i) => s.replace(`{${i}}`, p), text);

export default class CommissionBulkUpdate extends LightningElement {
    @api canConfigure = false;

    busy = false;
    busyText = '';
    notice = '';
    error = '';
    rows = [];
    ready = 0;
    problems = 0;
    saved = false;
    page = 1;
    onlyProblems = false;

    get text() { return TEXT; }
    get hasRows() { return this.rows.length > 0; }

    get shown() {
        return this.onlyProblems ? this.rows.filter((r) => !r.ok) : this.rows;
    }

    get pageCount() {
        return Math.max(1, Math.ceil(this.shown.length / PAGE_SIZE));
    }

    get pageRows() {
        const start = (this.page - 1) * PAGE_SIZE;
        return this.shown.slice(start, start + PAGE_SIZE).map((r) => ({
            ...r,
            rowClass: r.ok ? 'brow' : 'brow bad',
            becomes: r.ok ? r.newStatus : '—'
        }));
    }

    get pageLabel() { return fill(TEXT.pageOf, this.page, this.pageCount); }
    get onFirst() { return this.page <= 1; }
    get onLast() { return this.page >= this.pageCount; }

    get readyLine() { return fill(TEXT.readyLine, this.ready); }
    get problemLine() { return fill(TEXT.problemLine, this.problems); }
    get hasProblems() { return this.problems > 0; }

    get saveLabel() {
        if (this.busy) return TEXT.saving;
        if (this.ready === 0) return TEXT.nothingToSave;
        return this.ready === 1 ? TEXT.saveOne : fill(TEXT.saveMany, this.ready);
    }

    get saveDisabled() { return this.busy || this.ready === 0; }

    async handleDownload() {
        this.busy = true; this.busyText = TEXT.downloading; this.error = '';
        try {
            const file = await downloadTemplate();
            if (file.rows === 0) {
                this.notice = file.message;
                return;
            }
            this.notice = '';
            // Lightning Web Security refuses a Blob of type text/csv, so the file is handed to the
            // browser as a data address instead. The leading mark makes Excel open it as UTF-8.
            const link = document.createElement('a');
            link.href = 'data:text/csv;charset=utf-8,'
                + encodeURIComponent('\uFEFF' + file.content);
            link.download = file.fileName;
            link.click();
        } catch (e) {
            this.error = this.messageOf(e);
        } finally {
            this.busy = false;
        }
    }

    async handleFile(event) {
        const file = event.target.files && event.target.files[0];
        event.target.value = null;
        if (!file) return;
        this.busy = true; this.busyText = TEXT.reading; this.error = ''; this.notice = ''; this.saved = false;
        try {
            const body = await this.textOf(file);
            const preview = await readFile({ body });
            this.rows = preview.rows || [];
            this.ready = preview.ready;
            this.problems = preview.problems;
            this.notice = preview.message || '';
            this.page = 1;
        } catch (e) {
            this.error = this.messageOf(e);
        } finally {
            this.busy = false;
        }
    }

    /** Reads the chosen file. Uses the modern way where the browser has it, FileReader otherwise. */
    textOf(file) {
        if (typeof file.text === 'function') {
            return file.text();
        }
        return new Promise((resolve, reject) => {
            const reader = new FileReader();
            reader.onload = () => resolve(reader.result);
            reader.onerror = () => reject(new Error(TEXT.failed));
            reader.readAsText(file);
        });
    }

    async handleSave() {
        this.busy = true; this.busyText = TEXT.saving; this.error = '';
        try {
            const result = await save({ rowsJson: JSON.stringify(this.rows) });
            this.rows = result.rows || [];
            this.ready = result.ready;
            this.problems = result.problems;
            this.saved = true;
            this.notice = result.message || fill(TEXT.savedLine, result.ready);
            this.page = 1;
        } catch (e) {
            this.error = this.messageOf(e);
        } finally {
            this.busy = false;
        }
    }

    handleToggleProblems(event) {
        this.onlyProblems = event.target.checked;
        this.page = 1;
    }

    handlePrev() { if (this.page > 1) this.page -= 1; }
    handleNext() { if (this.page < this.pageCount) this.page += 1; }

    messageOf(error) {
        const body = error && error.body;
        return (body && body.message)
            || (Array.isArray(body) && body[0] && body[0].message)
            || (error && error.message)
            || TEXT.failed;
    }
}