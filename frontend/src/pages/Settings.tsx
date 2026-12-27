import { useEffect, useState } from "react";
import { getRestaurantInfo, updateRestaurantInfo, RestaurantInfo } from "@/services/api.service";
import { useToast } from "@/contexts/ToastContext";
import { useAuthStore } from "@/stores/auth.store";
import { extractApiError } from "@/lib/billing";
import {
  Box,
  Typography,
  Card,
  CardContent,
  TextField,
  Button,
  Grid,
  CircularProgress,
  Switch,
  FormControlLabel,
  Alert,
  Divider,
} from "@mui/material";
import { useNavigate } from "react-router-dom";
import { Storefront, Group } from "@mui/icons-material";

const RESTAURANT_EDIT_ROLES = new Set(["owner", "admin", "manager"]);

export const Settings = () => {
  const navigate = useNavigate();
  const tenants = useAuthStore((s) => s.tenants);
  const tenantId = useAuthStore((s) => s.tenantId);
  const currentRole = tenants.find((t) => String(t.id) === String(tenantId))?.role;
  const canEdit = currentRole ? RESTAURANT_EDIT_ROLES.has(currentRole) : false;

  const [info, setInfo] = useState<RestaurantInfo | null>(null);
  const [name, setName] = useState("");
  const [logo, setLogo] = useState("");
  const [gstin, setGstin] = useState("");
  const [gstApplicable, setGstApplicable] = useState(true);
  const [address, setAddress] = useState("");
  const [phone, setPhone] = useState("");
  const [email, setEmail] = useState("");
  const [footer, setFooter] = useState("");

  const [loading, setLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [loadError, setLoadError] = useState<string | null>(null);
  const { showToast } = useToast();

  const applyServerInfo = (data: RestaurantInfo) => {
    setInfo(data);
    setName(data.name || "");
    setLogo(data.logo || "");
    setGstin(data.gstin || "");
    setGstApplicable(Boolean(data.gst_applicable));
    setAddress(data.address || "");
    setPhone(data.phone || "");
    setEmail(data.email || "");
    setFooter(data.receipt_footer || "");
  };

  const fetchSettings = async () => {
    setLoading(true);
    setLoadError(null);
    try {
      const data = await getRestaurantInfo();
      applyServerInfo(data);
    } catch (error) {
      console.error(error);
      const msg = extractApiError(error, "Failed to fetch settings configuration.");
      setLoadError(msg);
      showToast(msg, "error");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    fetchSettings();
  }, []);

  const handleSaveSettings = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!canEdit || saving) return;

    setSaving(true);
    try {
      const updated = await updateRestaurantInfo({
        name,
        logo,
        gstin,
        gst_applicable: gstApplicable,
        address,
        phone,
        email,
        receipt_footer: footer,
      });
      applyServerInfo(updated);
      showToast("Restaurant settings saved successfully.", "success");
    } catch (error) {
      console.error(error);
      // Revert form state to the last persisted server snapshot so failed saves never leave stale toggles.
      if (info) {
        applyServerInfo(info);
      }
      showToast(extractApiError(error, "Failed to save settings."), "error");
    } finally {
      setSaving(false);
    }
  };

  if (loading) {
    return (
      <Box className="flex justify-center items-center h-64">
        <CircularProgress />
      </Box>
    );
  }

  if (loadError || !info) {
    return (
      <Box className="p-6 max-w-2xl">
        <Alert severity="error" className="mb-4">
          {loadError || "Unable to load restaurant settings."}
        </Alert>
        <Button variant="contained" onClick={fetchSettings}>
          Retry
        </Button>
      </Box>
    );
  }

  return (
    <Box className="p-6">
      <Box className="flex justify-between items-center mb-6 flex-wrap gap-3">
        <Typography variant="h4" className="font-bold text-slate-800 flex items-center gap-2">
          <Storefront className="text-3xl" /> Restaurant Profile Settings
        </Typography>
        <Box className="flex gap-2">
          <Button variant="contained" color="primary" startIcon={<Storefront />}>
            Profile
          </Button>
          <Button
            variant="outlined"
            color="primary"
            startIcon={<Group />}
            onClick={() => navigate("/users")}
          >
            User Directory
          </Button>
        </Box>
      </Box>

      {!canEdit && (
        <Alert severity="info" className="mb-4 max-w-3xl">
          You have read-only access to restaurant settings. Only owners, admins, or managers can update billing and GST settings.
        </Alert>
      )}

      <Grid container spacing={3}>
        <Grid size={{ xs: 12, md: 8 }}>
          <Card variant="outlined" className="shadow-sm">
            <CardContent className="p-6">
              <form onSubmit={handleSaveSettings} className="flex flex-col gap-4">
                <Grid container spacing={2}>
                  <Grid size={{ xs: 12, sm: 6 }}>
                    <TextField
                      label="Restaurant Name"
                      variant="outlined"
                      size="small"
                      fullWidth
                      disabled={!canEdit || saving}
                      value={name}
                      onChange={(e) => setName(e.target.value)}
                    />
                  </Grid>
                  <Grid size={{ xs: 12, sm: 6 }}>
                    <TextField
                      label="GSTIN Tax Reference"
                      variant="outlined"
                      size="small"
                      fullWidth
                      disabled={!canEdit || saving}
                      value={gstin}
                      onChange={(e) => setGstin(e.target.value)}
                    />
                  </Grid>

                  <Grid size={{ xs: 12 }}>
                    <Divider className="my-1" />
                    <Box className="p-3 bg-slate-50 rounded-lg border border-slate-200 mt-2">
                      <FormControlLabel
                        control={
                          <Switch
                            checked={gstApplicable}
                            disabled={!canEdit || saving}
                            onChange={(e) => setGstApplicable(e.target.checked)}
                            color="primary"
                          />
                        }
                        label={
                          <Typography className="font-semibold text-slate-800">
                            GST Applicable ({gstApplicable ? "Enabled" : "Disabled"})
                          </Typography>
                        }
                      />
                      <Typography variant="caption" className="text-slate-600 block mt-1">
                        Applies only to <strong>newly created orders</strong>. Existing and completed orders retain the GST applicability snapshot captured when they were created.
                      </Typography>
                    </Box>
                    <Divider className="mt-3" />
                  </Grid>

                  <Grid size={{ xs: 12, sm: 6 }}>
                    <TextField
                      label="Contact Phone"
                      variant="outlined"
                      size="small"
                      fullWidth
                      disabled={!canEdit || saving}
                      value={phone}
                      onChange={(e) => setPhone(e.target.value)}
                    />
                  </Grid>
                  <Grid size={{ xs: 12, sm: 6 }}>
                    <TextField
                      label="Contact Email"
                      variant="outlined"
                      size="small"
                      fullWidth
                      disabled={!canEdit || saving}
                      value={email}
                      onChange={(e) => setEmail(e.target.value)}
                    />
                  </Grid>
                  <Grid size={{ xs: 12 }}>
                    <TextField
                      label="Store Logo Image URL"
                      variant="outlined"
                      size="small"
                      fullWidth
                      disabled={!canEdit || saving}
                      value={logo}
                      onChange={(e) => setLogo(e.target.value)}
                    />
                  </Grid>
                  <Grid size={{ xs: 12 }}>
                    <TextField
                      label="Billing Address"
                      variant="outlined"
                      size="small"
                      multiline
                      rows={3}
                      fullWidth
                      disabled={!canEdit || saving}
                      value={address}
                      onChange={(e) => setAddress(e.target.value)}
                    />
                  </Grid>
                  <Grid size={{ xs: 12 }}>
                    <TextField
                      label="Receipt Footer Disclaimer"
                      variant="outlined"
                      size="small"
                      multiline
                      rows={2}
                      fullWidth
                      disabled={!canEdit || saving}
                      value={footer}
                      onChange={(e) => setFooter(e.target.value)}
                    />
                  </Grid>
                </Grid>

                {canEdit && (
                  <Box className="mt-4 flex justify-end">
                    <Button type="submit" variant="contained" color="primary" disabled={saving}>
                      {saving ? "Saving..." : "Save Configuration"}
                    </Button>
                  </Box>
                )}
              </form>
            </CardContent>
          </Card>
        </Grid>
      </Grid>
    </Box>
  );
};
export default Settings;
