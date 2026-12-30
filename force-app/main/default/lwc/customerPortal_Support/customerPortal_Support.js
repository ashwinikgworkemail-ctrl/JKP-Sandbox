import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import CP_ASSETS from '@salesforce/resourceUrl/customerPortalAssets';
import getSupportPageData from '@salesforce/apex/CustomerPortalController.getSupportPageData';
import createServiceRequest from '@salesforce/apex/CustomerPortalController.createServiceRequest';
import resolveServiceRequest from '@salesforce/apex/CustomerPortalController.resolveServiceRequest';
import ticketPhotoFolder from '@salesforce/apex/CustomerPortalController.ticketPhotoFolder';
import startTicketPhotoUpload from '@salesforce/apex/CustomerPortalController.startTicketPhotoUpload';
import uploadTicketPhotoChunk from '@salesforce/apex/CustomerPortalController.uploadTicketPhotoChunk';
import finishTicketPhotoUpload from '@salesforce/apex/CustomerPortalController.finishTicketPhotoUpload';

// Visible text (Figma pages 56-60). The page intro, DLP period, rows and the success text come from Apex.
const LABELS = {
    title: 'Support',
    raiseRequest: 'Raise a Service Request',
    loading: 'Loading your service requests...',
    loadError: 'Something went wrong while loading your service requests. Please try again.',
    retry: 'Retry',
    filter: 'Filter By Projects',
    unitFilter: 'Filter By Units',
    allUnits: 'All Units',
    colSr: 'Sr.',
    colDescription: 'Description',
    colProject: 'Project',
    colRequestId: 'Service request ID',
    colCreatedDate: 'Created Date',
    colType: 'Type',
    colStatus: 'Status',
    empty: 'No Service Request Raised',
    close: 'Close',
    modalTitle: 'Raise a service request',
    modalIntro:
        'Please select the type of issue that best matches your inquiry or request below. Our team is dedicated to ' +
        'addressing your needs promptly and efficiently. Thank you for choosing John Keells Properties! Your ' +
        'satisfaction is our priority.',
    issue: 'Select an issue',
    issuePlaceholder: 'Select an issue you have faced',
    property: 'Select Property',
    propertyPlaceholder: 'Select your property',
    unit: 'Select Unit No.',
    unitPlaceholder: 'Select your unit no.',
    location: 'Location',
    masterCategory: 'Master Category',
    subCategory: 'Sub Category',
    subject: 'Others',
    subjectPlaceholder: 'Write an Issue',
    description: 'Description',
    descriptionPlaceholder: 'Describe your issue',
    submit: 'Submit',
    contactPreference: 'How should we contact you?',
    contactPreferencePlaceholder: 'Select a contact method',
    photos: 'Photos of the defect (optional)',
    photosHint: 'JPG or PNG, up to 5 photos of 10 MB each.',
    photosUploading: 'Uploading your photos...',
    photosNotAttached:
        ' Your photos could not be attached, so our team may ask you for them when they contact you.',
    resolved: 'Resolved',
    resolvedHint: 'Fixed? Confirm here',
    confirmTitle: 'Has the defect been fixed?',
    confirmText:
        'Confirm only if the work on this ticket is done to your satisfaction. Your ticket will be closed. If the ' +
        'problem comes back later, you can raise a new ticket while your Defects Liability Period is running.',
    confirmYes: 'Yes, it is fixed',
    confirmNo: 'Not yet',
    resolveErrorMessage: 'Your ticket could not be closed just now. Please try again.',
    // used only when Apex returns no title / message (Figma p59 wording)
    successTitle: 'Your request has been raised successfully!',
    successMessage:
        'We have received your service request and it is now being reviewed by our team. Thank you for contacting ' +
        'JK Properties Estates.',
    submitErrorTitle: 'Unable to raise service request',
    submitErrorMessage: 'Something went wrong while raising the service request.'
};

const ERRORS = {
    property: 'Please select a property.',
    unitNumber: 'Please select your unit no.',
    issue: 'Please select an issue.',
    dlpLocation: 'Please select a location.',
    dlpMasterCategory: 'Please select a master category.',
    dlpSubCategory: 'Please select a sub category.',
    contactPreference: 'Please choose how we should contact you.',
    description: 'Please enter a description.'
};

// Icons traced from the Figma PDF (funnel p60, close X as in the shared modal)
const ICONS = {
    funnel:
        'M2.03 1.2H15.37A.83 .83 0 0 1 16.2 2.03V3.35A.83 .83 0 0 1 15.96 3.94L10.61 9.29A.83 .83 0 0 0 10.37 9.88' +
        'V15.13A.83 .83 0 0 1 9.33 15.94L7.66 15.52A.83 .83 0 0 1 7.03 14.72V9.88A.83 .83 0 0 0 6.79 9.29L1.44 3.94' +
        'A.83 .83 0 0 1 1.2 3.35V2.03A.83 .83 0 0 1 2.03 1.2Z',
    close: 'M14 1.41L12.59 0L7 5.59L1.41 0L0 1.41L5.59 7L0 12.59L1.41 14L7 8.41L12.59 14L14 12.59L8.41 7L14 1.41Z'
};

// Status -> shared badge colour (Figma p60: Pending red, Resolved green)
// New and the closed statuses in the mobile app's colours (orange, green); see .sr-badge_new / .sr-badge_closed
const STATUS_BADGES = {
    pending: 'cp-badge_pending',
    open: 'cp-badge_pending',
    new: 'sr-badge_new',
    'in progress': 'cp-badge_progress',
    'in-progress': 'cp-badge_progress',
    resolved: 'cp-badge_success',
    "waiting for customer's acknowledgement": 'cp-badge_progress',
    'issue closed': 'sr-badge_closed',
    completed: 'cp-badge_completed',
    closed: 'sr-badge_closed',
    cancelled: 'cp-badge_cancelled',
    canceled: 'cp-badge_cancelled'
};

const EMPTY_FORM = {
    property: '',
    unitNumber: '',
    issue: '',
    subject: '',
    description: '',
    dlpLocation: '',
    dlpMasterCategory: '',
    dlpSubCategory: '',
    contactPreference: ''
};

// The DLP ticket's "Preferred contact" (Case.DLP_Contact_Preference__c values)
const CONTACT_PREFERENCES = ['Phone', 'Email', 'Customer App'];

const PHOTO_TYPES = ['jpg', 'jpeg', 'png'];
const MAX_PHOTOS = 5;
const MAX_PHOTO_BYTES = 10 * 1024 * 1024;
// SharePoint takes upload pieces in multiples of 320 KB
const PHOTO_CHUNK = 5 * 320 * 1024;
// The ticket's folders are made in SharePoint a few seconds after the ticket
const FOLDER_WAIT_TRIES = 20;
const FOLDER_WAIT_MS = 1500;

function readAsBase64(blob) {
    return new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(reader.result.substring(reader.result.indexOf(',') + 1));
        reader.onerror = () => reject(reader.error);
        reader.readAsDataURL(blob);
    });
}

function pause(ms) {
    // eslint-disable-next-line @lwc/lwc/no-async-operation
    return new Promise((resolve) => setTimeout(resolve, ms));
}

// The server's message when it reads like a sentence for the customer; otherwise the fallback
function readableMessage(error, fallback) {
    const message = (error && error.body && error.body.message) || '';
    const readable = message && message.length < 200 && !/exception|system\.|field_|invalid_|apex|script-thrown/i.test(message);
    return readable ? message : fallback;
}

function badgeClass(status) {
    const key = String(status || '')
        .trim()
        .toLowerCase()
        .replace(/\s+/g, ' ');
    return 'cp-badge ' + (STATUS_BADGES[key] || 'cp-badge_neutral');
}

function selectClass(isEmpty, hasError) {
    let cls = 'cp-select';
    if (isEmpty) cls += ' sr-select_empty';
    if (hasError) cls += ' cp-input_invalid';
    return cls;
}

// A filter menu's option: highlighted when chosen (navy, as the My Accounts filter)
function decorateOption(opt) {
    return {
        ...opt,
        itemClass: opt.selected ? 'sr-filter__item sr-filter__item_active' : 'sr-filter__item',
        ariaSelected: opt.selected ? 'true' : 'false'
    };
}

export default class CustomerPortal_Support extends LightningElement {
    labels = LABELS;
    icons = ICONS;
    emptyImageUrl = CP_ASSETS + '/empty-state.svg';
    successImageUrl = CP_ASSETS + '/success-request.png';

    isLoading = true;
    hasError = false;
    pageDescription = '';
    dlpLabel = '';
    dlpPeriods = [];
    // every unit of the customer with its DLP line (running dates, or not started / expired)
    unitDlps = [];
    serviceRequests = [];
    projectFilters = [];
    issueOptions = [];
    propertyOptions = [];
    projectUnitGroups = [];
    dlpLocations = [];

    wiredResult;

    selectedProject = '';
    selectedUnit = '';

    isRequestModalOpen = false;
    isSuccessModalOpen = false;
    successTitle = '';
    successMessage = '';

    form = { ...EMPTY_FORM };
    showValidation = false;
    isSubmitting = false;
    submitError;

    // DLP photos chosen on the form, uploaded once the ticket exists
    photoFiles = [];
    photoError = '';
    isUploadingPhotos = false;

    // "Resolved" on a DLP ticket waiting for the customer (BRD QC 18.1)
    resolvingRequest;
    isResolving = false;
    actionError = '';

    // move focus into a modal once it has rendered
    focusModalPending = false;
    overlayPointerDown = false;

    @wire(getSupportPageData)
    wiredPageData(result) {
        this.wiredResult = result;
        const { data, error } = result;
        if (data) {
            this.isLoading = false;
            this.hasError = false;
            this.pageDescription = data.description;
            this.dlpLabel = data.dlpLabel;
            this.dlpPeriods = data.dlpPeriods || [];
            this.unitDlps = data.unitDlps || [];
            this.serviceRequests = data.serviceRequests || [];
            this.projectFilters = data.projectFilters || [];
            this.issueOptions = data.issueOptions || [];
            this.propertyOptions = data.propertyOptions || [];
            this.projectUnitGroups = data.projectUnitGroups || [];
            this.dlpLocations = data.dlpLocations || [];
        } else if (error) {
            this.isLoading = false;
            this.hasError = true;
            console.error('Error loading Support page data', error);
        }
    }

    renderedCallback() {
        if (this.focusModalPending) {
            const panel = this.template.querySelector('.cp-modal');
            if (panel) {
                this.focusModalPending = false;
                panel.focus();
            }
        }
        this.focusOpenMenuOption();
    }

    handleRetry() {
        this.hasError = false;
        this.isLoading = true;
        refreshApex(this.wiredResult).catch((error) => {
            this.isLoading = false;
            this.hasError = true;
            console.error('Retry failed', error);
        });
    }

    // ---------------------------------------------------------------
    // List (Figma p56 empty, p60 table)
    // ---------------------------------------------------------------

    get showContent() {
        return !this.isLoading && !this.hasError;
    }

    get hasRequests() {
        return this.serviceRequests.length > 0;
    }

    // The filters show while the customer has a ticket or a unit, as the mobile app lists every unit
    get showToolbar() {
        return this.hasRequests || this.unitDlps.length > 0;
    }

    // The DLP line of the unit picked (its dates, or "DLP not started" / "DLP is expired"); with no unit picked,
    // the DLPs running now (of the project picked)
    get visibleDlps() {
        if (this.selectedUnit) {
            return this.unitDlps.filter((u) => u.unitName === this.selectedUnit && this.inSelectedProject(u));
        }
        return this.dlpPeriods.filter((p) => this.inSelectedProject(p));
    }

    inSelectedProject(record) {
        return !this.selectedProject || record.projectName === this.selectedProject;
    }

    get unitFilterOptions() {
        const units = this.unitDlps.filter((u) => this.inSelectedProject(u));
        return [{ key: 'all', value: '', label: LABELS.allUnits, selected: !this.selectedUnit }].concat(
            units.map((u, index) => ({
                key: index + '-' + u.unitName,
                value: u.unitName,
                label: this.selectedProject ? u.unitName : u.unitName + ' (' + u.projectName + ')',
                selected: u.unitName === this.selectedUnit
            }))
        ).map(decorateOption);
    }

    get selectedUnitLabel() {
        return this.selectedUnit || LABELS.unitFilter;
    }

    handleUnitFilterChange(event) {
        this.selectedUnit = event.target.value || '';
    }

    get showDlp() {
        return this.hasRequests && !!this.dlpLabel;
    }

    get displayedRequests() {
        return this.serviceRequests
            .filter((r) => !this.selectedProject || r.projectName === this.selectedProject)
            .filter((r) => !this.selectedUnit || r.unitName === this.selectedUnit)
            .map((r, index) => ({
                ...r,
                key: r.id || 'sr-' + index,
                srNo: index + 1,
                badgeClass: badgeClass(r.status),
                showResolve: !!r.canResolve
            }));
    }

    get hasDisplayedRequests() {
        return this.displayedRequests.length > 0;
    }

    get filterOptions() {
        const options = this.projectFilters.slice();
        if (!options.some((o) => !o.value)) {
            options.unshift({ label: LABELS.filter, value: '' });
        }
        return options.map((opt, index) => decorateOption({
            ...opt,
            value: opt.value || '',
            key: index + '-' + (opt.value || ''),
            selected: (opt.value || '') === this.selectedProject
        }));
    }

    get selectedFilterLabel() {
        if (!this.selectedProject) return LABELS.filter;
        const match = this.projectFilters.find((o) => o.value === this.selectedProject);
        return match ? match.label : LABELS.filter;
    }

    // ---------------------------------------------------------------
    // The two filter menus (drawn by the page, as on My Accounts): one open at a time; a click anywhere outside the
    // filters closes it (the click still reaches what was clicked); Escape closes it, the arrow keys move in it.
    // ---------------------------------------------------------------
    openFilterMenu = '';
    clickInsideFilter = false;
    focusFirstOption = false;

    handleDocumentClick = () => {
        if (this.openFilterMenu && !this.clickInsideFilter) {
            this.openFilterMenu = '';
        }
        this.clickInsideFilter = false;
    };

    connectedCallback() {
        document.addEventListener('click', this.handleDocumentClick);
    }

    disconnectedCallback() {
        document.removeEventListener('click', this.handleDocumentClick);
    }

    // A menu opened from the keyboard puts the focus on its chosen option (renderedCallback)
    focusOpenMenuOption() {
        if (this.focusFirstOption && this.openFilterMenu) {
            this.focusFirstOption = false;
            const selected = this.template.querySelector('.sr-filter__item_active') || this.template.querySelector('.sr-filter__item');
            if (selected) {
                selected.focus();
            }
        }
    }

    get isProjectMenuOpen() {
        return this.openFilterMenu === 'project';
    }

    get isUnitMenuOpen() {
        return this.openFilterMenu === 'unit';
    }

    get projectMenuExpanded() {
        return this.isProjectMenuOpen ? 'true' : 'false';
    }

    get unitMenuExpanded() {
        return this.isUnitMenuOpen ? 'true' : 'false';
    }

    get projectFilterAriaLabel() {
        return LABELS.filter + ': ' + this.selectedFilterLabel;
    }

    get unitFilterAriaLabel() {
        return LABELS.unitFilter + ': ' + this.selectedUnitLabel;
    }

    handleFilterAreaClick() {
        this.clickInsideFilter = true;
    }

    toggleFilterMenu(event) {
        const menu = event.currentTarget.dataset.menu;
        this.openFilterMenu = this.openFilterMenu === menu ? '' : menu;
    }

    handleFilterButtonKeydown(event) {
        const menu = event.currentTarget.dataset.menu;
        if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
            event.preventDefault();
            this.openFilterMenu = menu;
            this.focusFirstOption = true;
        } else if (event.key === 'Escape' && this.openFilterMenu) {
            this.openFilterMenu = '';
        }
    }

    handleMenuSelect(event) {
        const { menu, value } = event.currentTarget.dataset;
        if (menu === 'unit') {
            this.handleUnitFilterChange({ target: { value } });
        } else {
            this.handleFilterChange({ target: { value } });
        }
        this.closeFilterMenu(menu);
    }

    handleMenuItemKeydown(event) {
        const item = event.currentTarget;
        if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            item.click();
        } else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
            event.preventDefault();
            const next = event.key === 'ArrowDown' ? item.nextElementSibling : item.previousElementSibling;
            if (next) {
                next.focus();
            }
        } else if (event.key === 'Escape') {
            event.preventDefault();
            this.closeFilterMenu(item.dataset.menu);
        } else if (event.key === 'Tab') {
            this.openFilterMenu = '';
        }
    }

    // Closes the menu and gives the focus back to its filter
    closeFilterMenu(menu) {
        this.openFilterMenu = '';
        const button = this.template.querySelector('.sr-filter__btn[data-menu="' + menu + '"]');
        if (button) {
            button.focus();
        }
    }

    handleFilterChange(event) {
        this.selectedProject = event.target.value || '';
        // a unit of another project no longer applies
        if (this.selectedUnit && !this.unitDlps.some((u) => u.unitName === this.selectedUnit && this.inSelectedProject(u))) {
            this.selectedUnit = '';
        }
    }

    // ---------------------------------------------------------------
    // Modals (Figma p57 / p58 form, p59 success)
    // ---------------------------------------------------------------

    handleOpenRequestModal() {
        this.form = { ...EMPTY_FORM };
        this.photoFiles = [];
        this.photoError = '';
        this.submitError = undefined;
        this.showValidation = false;
        this.isRequestModalOpen = true;
        this.focusModalPending = true;
    }

    handleCloseRequestModal() {
        if (this.isSubmitting) {
            return;
        }
        this.isRequestModalOpen = false;
    }

    handleCloseSuccessModal() {
        this.isSuccessModalOpen = false;
        this.successTitle = '';
        this.successMessage = '';
    }

    closeOpenModal() {
        if (this.resolvingRequest) {
            this.handleCancelResolve();
        } else if (this.isSuccessModalOpen) {
            this.handleCloseSuccessModal();
        } else if (this.isRequestModalOpen) {
            this.handleCloseRequestModal();
        }
    }

    // close on a click on the dimmed overlay only (not when a text selection inside the panel ends outside it)
    handleOverlayMouseDown(event) {
        this.overlayPointerDown = event.target === event.currentTarget;
    }

    handleOverlayClick(event) {
        const onOverlay = event.target === event.currentTarget && this.overlayPointerDown;
        this.overlayPointerDown = false;
        if (onOverlay) {
            this.closeOpenModal();
        }
    }

    handleModalKeydown(event) {
        if (event.key === 'Escape' || event.key === 'Esc') {
            event.stopPropagation();
            this.closeOpenModal();
        }
    }

    // ---------------------------------------------------------------
    // Select an issue (issue, property, unit, subject, description)
    // ---------------------------------------------------------------

    get issueOptionsView() {
        return this.issueOptions.map((o) => ({ ...o, selected: o.value === this.form.issue }));
    }

    get isIssueEmpty() {
        return !this.form.issue;
    }

    get selectedIssue() {
        return this.issueOptions.find((o) => o.value === this.form.issue) || null;
    }

    get isDlpIssue() {
        const selected = this.selectedIssue;
        return !!(selected && selected.value === 'DLP Issue');
    }



    // ---------------------------------------------------------------
    // Select Property -> Select Unit
    // ---------------------------------------------------------------

    get propertyOptionsView() {
        return this.propertyOptions.map((o) => ({ ...o, selected: o.value === this.form.property }));
    }

    get isPropertyEmpty() {
        return !this.form.property;
    }

    // The customer's own units in a property, as the mobile app lists them (API_UnitOptions): by unit no., a unit
    // without a unit no. left out
    unitsOfProperty(property) {
        const group = this.projectUnitGroups.find((g) => g.project === property);
        return (group && group.units ? group.units : []).filter((o) => o.label);
    }

    // The unit no. is what the ticket carries
    get unitOptionsView() {
        return this.unitsOfProperty(this.form.property)
            .map((o) => ({ key: o.value, value: o.label, label: o.label, selected: o.label === this.form.unitNumber }));
    }

    // Nothing to pick until a property is chosen
    get isUnitDisabled() {
        return !this.form.property;
    }

    get isUnitEmpty() {
        return !this.form.unitNumber;
    }

    // ---------------------------------------------------------------
    // DLP cascade: Location -> Master Category -> Sub Category
    // ---------------------------------------------------------------

    get dlpLocationOptionsView() {
        return this.dlpLocations.map((l) => ({
            label: l.label,
            value: l.value,
            selected: l.value === this.form.dlpLocation
        }));
    }

    get isDlpLocationEmpty() {
        return !this.form.dlpLocation;
    }

    get selectedDlpLocation() {
        return this.dlpLocations.find((l) => l.value === this.form.dlpLocation) || null;
    }

    get showMasterCategoryField() {
        return this.isDlpIssue && !!this.form.dlpLocation;
    }

    get dlpMasterCategoryOptionsView() {
        const loc = this.selectedDlpLocation;
        const masters = loc && loc.masterCategories ? loc.masterCategories : [];
        return masters.map((m) => ({
            label: m.label,
            value: m.value,
            selected: m.value === this.form.dlpMasterCategory
        }));
    }

    get isDlpMasterCategoryEmpty() {
        return !this.form.dlpMasterCategory;
    }

    get selectedDlpMasterCategory() {
        const loc = this.selectedDlpLocation;
        if (!loc || !loc.masterCategories) return null;
        return loc.masterCategories.find((m) => m.value === this.form.dlpMasterCategory) || null;
    }

    get showSubCategoryField() {
        return this.isDlpIssue && !!this.form.dlpMasterCategory;
    }

    get dlpSubCategoryOptionsView() {
        const master = this.selectedDlpMasterCategory;
        const subs = master && master.subCategories ? master.subCategories : [];
        return subs.map((s) => ({
            label: s.label,
            value: s.value,
            selected: s.value === this.form.dlpSubCategory
        }));
    }

    get isDlpSubCategoryEmpty() {
        return !this.form.dlpSubCategory;
    }

    get contactPreferenceOptionsView() {
        return CONTACT_PREFERENCES.map((value) => ({
            label: value,
            value,
            selected: value === this.form.contactPreference
        }));
    }

    get isContactPreferenceEmpty() {
        return !this.form.contactPreference;
    }

    get contactPreferenceSelectClass() {
        return selectClass(this.isContactPreferenceEmpty, !!this.errors.contactPreference);
    }

    // ---------------------------------------------------------------
    // DLP photos (BRD QC 14.1)
    // ---------------------------------------------------------------

    get hasPhotos() {
        return this.photoFiles.length > 0;
    }

    get photoList() {
        return this.photoFiles.map((f, index) => ({ key: index + '-' + f.name, name: f.name }));
    }

    handlePhotoChange(event) {
        const chosen = Array.from(event.target.files || []);
        const problems = [];
        const kept = [];
        chosen.forEach((file) => {
            const extension = file.name.includes('.') ? file.name.split('.').pop().toLowerCase() : '';
            if (!PHOTO_TYPES.includes(extension)) {
                problems.push(file.name + ' is not a JPG or PNG photo.');
            } else if (file.size > MAX_PHOTO_BYTES) {
                problems.push(file.name + ' is larger than 10 MB.');
            } else {
                kept.push(file);
            }
        });
        if (kept.length > MAX_PHOTOS) {
            problems.push('Only the first ' + MAX_PHOTOS + ' photos will be attached.');
        }
        this.photoFiles = kept.slice(0, MAX_PHOTOS);
        this.photoError = problems.join(' ');
    }

    // Puts the chosen photos into the new ticket's "Defect Photos" folder; true when every photo went up
    async uploadPhotos(caseId) {
        let folderReady = false;
        for (let attempt = 0; attempt < FOLDER_WAIT_TRIES && !folderReady; attempt++) {
            // eslint-disable-next-line no-await-in-loop
            folderReady = !!(await ticketPhotoFolder({ caseId }));
            if (!folderReady) {
                // eslint-disable-next-line no-await-in-loop
                await pause(FOLDER_WAIT_MS);
            }
        }
        if (!folderReady) {
            return false;
        }
        let allUploaded = true;
        for (const file of this.photoFiles) {
            try {
                // eslint-disable-next-line no-await-in-loop
                const uploadUrl = await startTicketPhotoUpload({ caseId, fileName: file.name });
                let itemId;
                for (let start = 0; start < file.size; start += PHOTO_CHUNK) {
                    const end = Math.min(start + PHOTO_CHUNK, file.size);
                    // eslint-disable-next-line no-await-in-loop
                    const base64Chunk = await readAsBase64(file.slice(start, end));
                    // eslint-disable-next-line no-await-in-loop
                    const result = await uploadTicketPhotoChunk({
                        caseId,
                        uploadUrl,
                        base64Chunk,
                        startByte: start,
                        endByte: end,
                        totalSize: file.size
                    });
                    if (result && result.itemId) {
                        itemId = result.itemId;
                    }
                }
                if (!itemId) {
                    allUploaded = false;
                } else {
                    // eslint-disable-next-line no-await-in-loop
                    await finishTicketPhotoUpload({ caseId, itemId, fileName: file.name });
                }
            } catch (error) {
                console.error('A defect photo was not uploaded', error);
                allUploaded = false;
            }
        }
        return allUploaded;
    }

    // ---------------------------------------------------------------
    // "Resolved" (BRD QC 18.1, path A): the customer closes their own DLP ticket
    // ---------------------------------------------------------------

    handleResolveClick(event) {
        const id = event.currentTarget.dataset.id;
        this.actionError = '';
        this.resolvingRequest = this.serviceRequests.find((r) => r.id === id);
        this.focusModalPending = true;
    }

    handleCancelResolve() {
        if (this.isResolving) {
            return;
        }
        this.resolvingRequest = undefined;
    }

    get isConfirmOpen() {
        return !!this.resolvingRequest;
    }

    get resolvingTicketNumber() {
        return this.resolvingRequest ? this.resolvingRequest.serviceRequestId : '';
    }

    async handleConfirmResolve() {
        if (!this.resolvingRequest || this.isResolving) {
            return;
        }
        this.isResolving = true;
        try {
            const response = await resolveServiceRequest({ caseId: this.resolvingRequest.id });
            this.resolvingRequest = undefined;
            this.successTitle = (response && response.title) || LABELS.successTitle;
            this.successMessage = (response && response.message) || '';
            this.isSuccessModalOpen = true;
            this.focusModalPending = true;
            refreshApex(this.wiredResult).catch((error) => {
                console.error('Refresh after resolving failed', error);
            });
        } catch (error) {
            console.error('Error resolving the ticket', error);
            this.resolvingRequest = undefined;
            this.actionError = readableMessage(error, LABELS.resolveErrorMessage);
            refreshApex(this.wiredResult).catch(() => {});
        } finally {
            this.isResolving = false;
        }
    }

    // ---------------------------------------------------------------
    // Field changes; each reset follows the real dependency between the fields
    // ---------------------------------------------------------------

    handleFieldChange(event) {
        const field = event.currentTarget.dataset.field;
        const value = event.currentTarget.value;
        const updated = { ...this.form, [field]: value };

        if (field === 'property') {
            // one unit of theirs in that property: it is picked for them; otherwise they choose it
            const units = this.unitsOfProperty(value);
            updated.unitNumber = units.length === 1 ? units[0].label : '';
        } else if (field === 'issue') {
            const selected = this.issueOptions.find((o) => o.value === value);
            if (!selected || !selected.requiresDetails) {
                updated.subject = updated.subject || '';
            }
            updated.dlpLocation = '';
            updated.dlpMasterCategory = '';
            updated.dlpSubCategory = '';
            updated.contactPreference = '';
            this.photoFiles = [];
            this.photoError = '';
        } else if (field === 'dlpLocation') {
            updated.dlpMasterCategory = '';
            updated.dlpSubCategory = '';
        } else if (field === 'dlpMasterCategory') {
            updated.dlpSubCategory = '';
        }

        this.form = updated;
    }

    validationErrors() {
        const f = this.form;
        const errs = {};
        if (!f.property) errs.property = ERRORS.property;
        if (!f.unitNumber || !f.unitNumber.trim()) errs.unitNumber = ERRORS.unitNumber;
        if (!f.issue) errs.issue = ERRORS.issue;

        if (this.isDlpIssue) {
            if (!f.dlpLocation) errs.dlpLocation = ERRORS.dlpLocation;
            if (!f.dlpMasterCategory) errs.dlpMasterCategory = ERRORS.dlpMasterCategory;
            if (!f.dlpSubCategory) errs.dlpSubCategory = ERRORS.dlpSubCategory;
            if (!f.contactPreference) errs.contactPreference = ERRORS.contactPreference;
        }

        if (!f.description || !f.description.trim()) errs.description = ERRORS.description;
        return errs;
    }

    get errors() {
        return this.showValidation ? this.validationErrors() : {};
    }

    get isFormComplete() {
        return Object.keys(this.validationErrors()).length === 0;
    }

    // Figma p57 greys the button out until the form is complete; it stays clickable so a click lists what is missing
    get submitAriaDisabled() {
        return this.isFormComplete ? 'false' : 'true';
    }

    get issueSelectClass() {
        return selectClass(this.isIssueEmpty, !!this.errors.issue);
    }

    get propertySelectClass() {
        return selectClass(this.isPropertyEmpty, !!this.errors.property);
    }

    get unitSelectClass() {
        return selectClass(this.isUnitEmpty, !!this.errors.unitNumber);
    }

    // "Others" opens once an issue is chosen (Figma: greyed out before)
    get isOthersDisabled() {
        return !this.form.issue;
    }

    get dlpLocationSelectClass() {
        return selectClass(this.isDlpLocationEmpty, !!this.errors.dlpLocation);
    }

    get dlpMasterCategorySelectClass() {
        return selectClass(this.isDlpMasterCategoryEmpty, !!this.errors.dlpMasterCategory);
    }

    get dlpSubCategorySelectClass() {
        return selectClass(this.isDlpSubCategoryEmpty, !!this.errors.dlpSubCategory);
    }

    get subjectInputClass() {
        return 'cp-input';
    }

    get descriptionClass() {
        return this.errors.description ? 'cp-textarea sr-textarea cp-input_invalid' : 'cp-textarea sr-textarea';
    }

    async handleSubmit() {
        this.showValidation = true;
        if (Object.keys(this.validationErrors()).length > 0 || this.isSubmitting) {
            return;
        }

        this.isSubmitting = true;
        this.submitError = undefined;
        try {
            const response = await createServiceRequest({
                issueType: this.form.issue,
                propertyName: this.form.property,
                unitNumber: this.form.unitNumber.trim(),
                subject: this.form.subject.trim(),
                description: this.form.description.trim(),
                dlpLocation: this.isDlpIssue ? this.form.dlpLocation : '',
                dlpMasterCategory: this.isDlpIssue ? this.form.dlpMasterCategory : '',
                dlpSubCategory: this.isDlpIssue ? this.form.dlpSubCategory : '',
                contactPreference: this.isDlpIssue ? this.form.contactPreference : ''
            });

            if (response && response.success === false) {
                this.submitError = LABELS.submitErrorMessage;
                return;
            }

            let photosNote = '';
            if (this.isDlpIssue && this.hasPhotos && response && response.caseId) {
                this.isUploadingPhotos = true;
                const allUploaded = await this.uploadPhotos(response.caseId);
                this.isUploadingPhotos = false;
                photosNote = allUploaded ? '' : LABELS.photosNotAttached;
            }

            this.isRequestModalOpen = false;
            this.photoFiles = [];
            this.successTitle = (response && response.title) || LABELS.successTitle;
            this.successMessage = ((response && response.message) || LABELS.successMessage) + photosNote;
            this.isSuccessModalOpen = true;
            this.focusModalPending = true;

            refreshApex(this.wiredResult).catch((error) => {
                console.error('Refresh after submit failed', error);
            });
        } catch (error) {
            // Toasts do not show on this site: the reason stays in the popup, in the server's words when they read
            // like a sentence for the customer
            console.error('Error raising service request', error);
            this.submitError = readableMessage(error, LABELS.submitErrorMessage);
        } finally {
            this.isSubmitting = false;
            this.isUploadingPhotos = false;
        }
    }


    get submitLabel() {
        return this.isUploadingPhotos ? LABELS.photosUploading : LABELS.submit;
    }
}