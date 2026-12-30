import { LightningElement, api } from 'lwc';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';

/**
 * The common frame of the JKP action screens (Lead and Sales flow): branded header with the screen's
 * title, gold accent bar, the screen's body (default slot) and a footer whose buttons come from the
 * "footer" slot. A screen keeps only its own content; its stylesheet imports c/jkpActionStyles for
 * the shared building blocks (sections, banners, detail grid, tables, buttons).
 *
 * <c-jkp-action-shell heading="Deposit Overdue" subtitle={bookingName} busy={saving}>
 *     ...body...
 *     <div slot="footer">...buttons...</div>
 * </c-jkp-action-shell>
 */
export default class JkpActionShell extends LightningElement {
    @api heading;
    @api subtitle;
    /** Shows a spinner over the body while the screen saves or loads. */
    @api busy = false;

    logo = LOGO_WHITE;
}