import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import getBanner from '@salesforce/apex/PortalBannerController.getBanner';
import saveBanner from '@salesforce/apex/PortalBannerController.saveBanner';
import removeBanner from '@salesforce/apex/PortalBannerController.removeBanner';

// Only these three, by what the browser calls the file and by how the name ends: a file renamed to .png is still
// refused, because the picture is read before it is sent and an unreadable one never gets that far.
const ALLOWED_TYPES = ['image/png', 'image/jpeg'];
const ALLOWED_EXTENSIONS = ['png', 'jpg', 'jpeg'];

export default class PortalBannerUpload extends LightningElement {

    rules = null;
    currentBanner = null;
    uploadedOn = null;
    wiredBanner;

    // The picture waiting to be saved, once it has passed every rule
    chosen = null;
    previewUrl = null;
    previewSize = '';
    fileName = '';

    error = '';
    saving = false;

    @wire(getBanner)
    wiredGetBanner(result) {
        this.wiredBanner = result;
        if (result.data) {
            this.rules = result.data;
            this.uploadedOn = result.data.uploadedOn || null;
            this.currentBanner = result.data.bannerUrl || null;
        } else if (result.error) {
            this.error = this.messageFrom(result.error);
        }
    }

    // ---------- what the page tells people before they choose ----------
    get accept() {
        return '.png,.jpg,.jpeg';
    }

    get idealText() {
        return this.rules ? `${this.rules.idealWidth} x ${this.rules.idealHeight} pixels` : '';
    }

    get rangeText() {
        if (!this.rules) {
            return '';
        }
        return `between ${this.rules.minWidth} x ${this.rules.minHeight} and ${this.rules.maxWidth} x ${this.rules.maxHeight}`;
    }

    get maxSizeText() {
        return this.rules ? `${Math.round(this.rules.maxBytes / (1024 * 1024))} MB` : '';
    }

    get hasCurrentBanner() {
        return !!this.currentBanner;
    }

    get hasChosen() {
        return !!this.chosen;
    }

    get hasError() {
        return !!this.error;
    }

    get saveDisabled() {
        return !this.chosen || this.saving;
    }

    get dropZoneClass() {
        return this.error ? 'drop-zone drop-zone_bad' : 'drop-zone';
    }

    // ---------- choosing a picture ----------
    handleFileChange(event) {
        const file = event.target.files && event.target.files[0];
        // Chosen then cancelled: leave whatever was already accepted in place
        if (!file) {
            return;
        }
        this.check(file);
    }

    handleDragOver(event) {
        event.preventDefault();
    }

    handleDrop(event) {
        event.preventDefault();
        const file = event.dataTransfer && event.dataTransfer.files && event.dataTransfer.files[0];
        if (file) {
            this.check(file);
        }
    }

    handleBrowse() {
        const input = this.template.querySelector('input[type="file"]');
        if (input) {
            input.click();
        }
    }

    /** Every rule, in the order that gives the clearest answer: type, then weight, then the picture's own size. */
    async check(file) {
        this.clearChoice();
        const extension = (file.name || '').split('.').pop().toLowerCase();
        if (!ALLOWED_TYPES.includes(file.type) || !ALLOWED_EXTENSIONS.includes(extension)) {
            this.error = 'The banner must be a PNG, JPG or JPEG picture.';
            return;
        }
        if (this.rules && file.size > this.rules.maxBytes) {
            this.error = `That file is ${this.mb(file.size)} MB. The banner must be ${this.maxSizeText} or smaller.`;
            return;
        }

        let size;
        try {
            size = await this.measure(file);
        } catch (e) {
            this.error = 'That file could not be read as a picture. Choose a PNG or JPG.';
            return;
        }

        const complaint = this.complaintAbout(size);
        if (complaint) {
            this.error = complaint;
            return;
        }

        this.chosen = file;
        this.fileName = file.name;
        this.previewSize = `${size.width} x ${size.height} pixels, ${this.mb(file.size)} MB`;
        this.previewUrl = URL.createObjectURL(file);
    }

    /** Decodes the picture far enough to read its real width and height. */
    measure(file) {
        return new Promise((resolve, reject) => {
            const url = URL.createObjectURL(file);
            const image = new Image();
            image.onload = () => {
                const size = { width: image.naturalWidth, height: image.naturalHeight };
                URL.revokeObjectURL(url);
                if (!size.width || !size.height) {
                    reject(new Error('no size'));
                    return;
                }
                resolve(size);
            };
            image.onerror = () => {
                URL.revokeObjectURL(url);
                reject(new Error('not a picture'));
            };
            image.src = url;
        });
    }

    // The same rules the server applies, so nothing is sent that would only come back refused
    complaintAbout(size) {
        const r = this.rules;
        if (!r) {
            return null;
        }
        if (size.width < r.minWidth || size.height < r.minHeight) {
            return `That picture is too small (${size.width} x ${size.height}). The banner must be at least `
                + `${r.minWidth} x ${r.minHeight} pixels; ${r.idealWidth} x ${r.idealHeight} is best.`;
        }
        if (size.width > r.maxWidth || size.height > r.maxHeight) {
            return `That picture is too large (${size.width} x ${size.height}). The banner must be no more than `
                + `${r.maxWidth} x ${r.maxHeight} pixels; ${r.idealWidth} x ${r.idealHeight} is best.`;
        }
        const ratio = size.width / size.height;
        if (ratio < r.minRatio || ratio > r.maxRatio) {
            return `That picture is the wrong shape (${size.width} x ${size.height}). The banner slot is wide and short, `
                + `so use a picture about ${r.idealWidth} x ${r.idealHeight} pixels.`;
        }
        return null;
    }

    // ---------- saving ----------
    async handleSave() {
        if (!this.chosen || this.saving) {
            return;
        }
        this.saving = true;
        this.error = '';
        try {
            const picture = await this.base64Of(this.chosen);
            await saveBanner({ fileName: this.chosen.name, picture });
            this.toast('Banner uploaded', 'The Partner Portal home banner has been updated.', 'success');
            this.clearChoice();
            await refreshApex(this.wiredBanner);
        } catch (e) {
            this.error = this.messageFrom(e);
        } finally {
            this.saving = false;
        }
    }

    async handleRemove() {
        this.saving = true;
        this.error = '';
        try {
            await removeBanner();
            this.toast('Banner removed', 'The banner file has been deleted. The portal shows its plain banner again.', 'success');
            await refreshApex(this.wiredBanner);
        } catch (e) {
            this.error = this.messageFrom(e);
        } finally {
            this.saving = false;
        }
    }

    base64Of(file) {
        return new Promise((resolve, reject) => {
            const reader = new FileReader();
            // The reader hands back "data:image/png;base64,AAAA"; only what follows the comma is the picture
            reader.onload = () => resolve(String(reader.result).split(',')[1]);
            reader.onerror = () => reject(new Error('unreadable'));
            reader.readAsDataURL(file);
        });
    }

    handleClearChoice() {
        this.clearChoice();
    }

    clearChoice() {
        if (this.previewUrl) {
            URL.revokeObjectURL(this.previewUrl);
        }
        this.chosen = null;
        this.previewUrl = null;
        this.previewSize = '';
        this.fileName = '';
        this.error = '';
        const input = this.template.querySelector('input[type="file"]');
        if (input) {
            input.value = null;
        }
    }

    disconnectedCallback() {
        if (this.previewUrl) {
            URL.revokeObjectURL(this.previewUrl);
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    mb(bytes) {
        return (bytes / (1024 * 1024)).toFixed(1);
    }

    messageFrom(error) {
        return (error && error.body && error.body.message)
            || (error && error.message)
            || 'Something went wrong. Please try again.';
    }
}