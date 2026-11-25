import logging

from odoo import api, models

_logger = logging.getLogger(__name__)


class ResPartnerMrpMapping(models.Model):
    _inherit = 'res.partner'

    def _ff_mrp_for_territory(self, cache=None):
        """The MRP of this contact's territory: the one set on its City / Town (or named like its price category),
        else the MRP that lists its District / Territory. An empty recordset when there is none."""
        self.ensure_one()
        Option = self.env['ff.partner.option'].sudo()
        cache = cache if cache is not None else {}
        territory = self.ff_territory_id if 'ff_territory_id' in self._fields else False
        if territory:
            key = ('t', territory.id)
            if key not in cache:
                cache[key] = territory.sudo().ff_mrp_option() if hasattr(territory, 'ff_mrp_option') else Option
            if cache[key]:
                return cache[key]
        district = self.ff_district_id if 'ff_district_id' in self._fields else False
        if district:
            key = ('d', district.id)
            if key not in cache:
                cache[key] = Option.search([('kind', '=', 'mrp'), ('active', '=', True),
                                            ('territory_ids', 'in', district.ids)], order='sequence, id', limit=1)
            return cache[key]
        return Option

    @api.model
    def _cron_map_mrp_from_territory(self, limit=2000):
        """Give every onboarded outlet and distributor that has no MRP the MRP of its territory."""
        partners = self.sudo().search([
            ('ff_is_client', '=', True), ('ff_status', '=', 'onboarded'), ('ff_mrp_id', '=', False),
            ('ff_category_type', 'in', ('outlet', 'distributor')), ('active', '=', True)], limit=limit)
        return partners.ff_apply_territory_mrp()

    def ff_apply_territory_mrp(self):
        """Set the MRP from the territory on these contacts (the ones that have one already are left alone).
        Returns [mapped, with no MRP on their territory]."""
        cache, mapped, missing = {}, 0, 0
        for partner in self.sudo().filtered(lambda p: not p.ff_mrp_id):
            option = partner._ff_mrp_for_territory(cache)
            if option:
                partner.with_context(mail_notrack=True).write({'ff_mrp_id': option.id})
                mapped += 1
            else:
                missing += 1
        _logger.info('MRP from territory: %s contacts mapped, %s have no MRP on their territory.', mapped, missing)
        return [mapped, missing]
