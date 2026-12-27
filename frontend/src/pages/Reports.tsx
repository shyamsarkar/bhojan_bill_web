import { useEffect, useState } from "react";
import { getReports, ReportData } from "@/services/api.service";
import { useToast } from "@/contexts/ToastContext";
import { extractApiError, formatINR } from "@/lib/billing";
import { normalizeReportView } from "@/lib/reports";
import {
  Box,
  Typography,
  Grid,
  Card,
  CardContent,
  TextField,
  Button,
  TableContainer,
  Table,
  TableHead,
  TableRow,
  TableCell,
  TableBody,
  Paper,
  CircularProgress,
  Alert,
} from "@mui/material";
import { AttachMoney, ShoppingBasket, LocalOffer, RequestQuote, RoomService } from "@mui/icons-material";

export const Reports = () => {
  const today = new Date().toISOString().split("T")[0];
  const thirtyDaysAgo = new Date(Date.now() - 30 * 24 * 60 * 60 * 1000)
    .toISOString()
    .split("T")[0];

  const [startDate, setStartDate] = useState(thirtyDaysAgo);
  const [endDate, setEndDate] = useState(today);
  const [reportData, setReportData] = useState<ReportData | null>(null);
  const [loading, setLoading] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const { showToast } = useToast();

  const fetchReports = async () => {
    setLoading(true);
    setErrorMsg(null);
    try {
      const data = await getReports(startDate, endDate);
      setReportData(data);
    } catch (error) {
      console.error(error);
      const msg = extractApiError(error, "Failed to fetch sales reports.");
      setErrorMsg(msg);
      showToast(msg, "error");
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    fetchReports();
  }, []);

  const renderBody = () => {
    if (loading) {
      return (
        <Box className="flex justify-center items-center h-64">
          <CircularProgress />
        </Box>
      );
    }

    if (errorMsg) {
      return (
        <Alert severity="error" className="mb-6">
          {errorMsg}
        </Alert>
      );
    }

    const view = normalizeReportView(reportData);
    if (!view) {
      return (
        <Paper variant="outlined" className="p-8 text-center text-slate-500">
          No report data available.
        </Paper>
      );
    }

    return (
      <>
        {view.missingSections.length > 0 && (
          <Alert severity="warning" className="mb-4">
            Incomplete report response received (missing: {view.missingSections.join(", ")}). Unavailable values are shown as &mdash;.
          </Alert>
        )}

        <Typography variant="caption" className="text-slate-600 block mb-4">
          Reporting basis: <strong>{view.dateRangeLabel}</strong> — completed orders only.
        </Typography>

        {/* Analytics Cards */}
        <Grid container spacing={2} className="mb-6">
          <Grid size={{ xs: 12, sm: 6, md: 4, lg: 2.4 }}>
            <Card variant="outlined" className="shadow-sm border-l-4 border-l-blue-500 h-full">
              <CardContent className="p-4 flex items-center justify-between">
                <Box>
                  <Typography variant="caption" className="text-slate-500 block">
                    TOTAL REVENUE
                  </Typography>
                  <Typography variant="h6" className="font-bold text-slate-800">
                    {view.totalRevenue}
                  </Typography>
                </Box>
                <AttachMoney className="text-blue-500 text-3xl" />
              </CardContent>
            </Card>
          </Grid>

          <Grid size={{ xs: 12, sm: 6, md: 4, lg: 2.4 }}>
            <Card variant="outlined" className="shadow-sm border-l-4 border-l-emerald-500 h-full">
              <CardContent className="p-4 flex items-center justify-between">
                <Box>
                  <Typography variant="caption" className="text-slate-500 block">
                    ORDERS COMPLETED
                  </Typography>
                  <Typography variant="h6" className="font-bold text-slate-800">
                    {view.totalOrders}
                  </Typography>
                </Box>
                <ShoppingBasket className="text-emerald-500 text-3xl" />
              </CardContent>
            </Card>
          </Grid>

          <Grid size={{ xs: 12, sm: 6, md: 4, lg: 2.4 }}>
            <Card variant="outlined" className="shadow-sm border-l-4 border-l-amber-500 h-full">
              <CardContent className="p-4 flex items-center justify-between">
                <Box>
                  <Typography variant="caption" className="text-slate-500 block">
                    TOTAL DISCOUNTS
                  </Typography>
                  <Typography variant="h6" className="font-bold text-slate-800">
                    {view.totalDiscount}
                  </Typography>
                </Box>
                <LocalOffer className="text-amber-500 text-3xl" />
              </CardContent>
            </Card>
          </Grid>

          <Grid size={{ xs: 12, sm: 6, md: 4, lg: 2.4 }}>
            <Card variant="outlined" className="shadow-sm border-l-4 border-l-teal-500 h-full">
              <CardContent className="p-4 flex items-center justify-between">
                <Box>
                  <Typography variant="caption" className="text-slate-500 block">
                    SERVICE CHARGES
                  </Typography>
                  <Typography variant="h6" className="font-bold text-slate-800">
                    {view.totalServiceCharge}
                  </Typography>
                </Box>
                <RoomService className="text-teal-500 text-3xl" />
              </CardContent>
            </Card>
          </Grid>

          <Grid size={{ xs: 12, sm: 6, md: 4, lg: 2.4 }}>
            <Card variant="outlined" className="shadow-sm border-l-4 border-l-indigo-500 h-full">
              <CardContent className="p-4 flex items-center justify-between">
                <Box>
                  <Typography variant="caption" className="text-slate-500 block">
                    TOTAL TAXES (GST)
                  </Typography>
                  <Typography variant="h6" className="font-bold text-slate-800">
                    {view.totalTax}
                  </Typography>
                </Box>
                <RequestQuote className="text-indigo-500 text-3xl" />
              </CardContent>
            </Card>
          </Grid>
        </Grid>

        {/* Breakdown Details */}
        <Grid container spacing={4}>
          {/* Payment Modes Split */}
          <Grid size={{ xs: 12, md: 6 }}>
            <Typography variant="h6" className="font-bold text-slate-800 mb-3">
              Payment Method Split
            </Typography>
            <TableContainer component={Paper} variant="outlined" className="shadow-sm">
              <Table>
                <TableHead className="bg-slate-50">
                  <TableRow>
                    <TableCell className="font-bold text-slate-700">Payment Mode</TableCell>
                    <TableCell className="font-bold text-slate-700" align="right">
                      Revenue Collected
                    </TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {!view.paymentModesAvailable ? (
                    <TableRow>
                      <TableCell colSpan={2} align="center" className="text-slate-500 py-6">
                        Payment breakdown unavailable.
                      </TableCell>
                    </TableRow>
                  ) : view.paymentModes.length === 0 ? (
                    <TableRow>
                      <TableCell colSpan={2} align="center" className="text-slate-500 py-6">
                        No sales data in this date range.
                      </TableCell>
                    </TableRow>
                  ) : (
                    view.paymentModes.map((modeData) => (
                      <TableRow key={modeData.mode} hover>
                        <TableCell className="font-medium text-slate-800">
                          {modeData.mode}
                        </TableCell>
                        <TableCell align="right" className="font-bold text-slate-800">
                          {formatINR(modeData.revenue)}
                        </TableCell>
                      </TableRow>
                    ))
                  )}
                </TableBody>
              </Table>
            </TableContainer>
          </Grid>

          {/* Category Split */}
          <Grid size={{ xs: 12, md: 6 }}>
            <Typography variant="h6" className="font-bold text-slate-800 mb-1">
              Gross Item Sales by Category
            </Typography>
            <Typography variant="caption" className="text-slate-500 block mb-2">
              {view.categoryBasisLabel}
            </Typography>
            <TableContainer component={Paper} variant="outlined" className="shadow-sm">
              <Table>
                <TableHead className="bg-slate-50">
                  <TableRow>
                    <TableCell className="font-bold text-slate-700">Category</TableCell>
                    <TableCell className="font-bold text-slate-700" align="right">
                      Gross Sales
                    </TableCell>
                  </TableRow>
                </TableHead>
                <TableBody>
                  {!view.categoriesAvailable ? (
                    <TableRow>
                      <TableCell colSpan={2} align="center" className="text-slate-500 py-6">
                        Category breakdown unavailable.
                      </TableCell>
                    </TableRow>
                  ) : view.categories.length === 0 ? (
                    <TableRow>
                      <TableCell colSpan={2} align="center" className="text-slate-500 py-6">
                        No categories matched sales data.
                      </TableCell>
                    </TableRow>
                  ) : (
                    view.categories.map((catData) => (
                      <TableRow key={catData.category} hover>
                        <TableCell className="font-medium text-slate-800">
                          {catData.category}
                        </TableCell>
                        <TableCell align="right" className="font-bold text-slate-800">
                          {formatINR(catData.gross_sales)}
                        </TableCell>
                      </TableRow>
                    ))
                  )}
                </TableBody>
              </Table>
            </TableContainer>
          </Grid>
        </Grid>
      </>
    );
  };

  return (
    <Box className="p-6">
      <Box className="flex justify-between items-center mb-6">
        <Typography variant="h4" className="font-bold text-slate-800">
          Sales & Analytics Reports
        </Typography>
      </Box>

      {/* Date Range Selector */}
      <Paper variant="outlined" className="p-4 mb-6 shadow-sm flex items-center gap-4 flex-wrap">
        <TextField
          label="Start Date"
          type="date"
          slotProps={{ inputLabel: { shrink: true } }}
          size="small"
          value={startDate}
          onChange={(e) => setStartDate(e.target.value)}
        />
        <TextField
          label="End Date"
          type="date"
          slotProps={{ inputLabel: { shrink: true } }}
          size="small"
          value={endDate}
          onChange={(e) => setEndDate(e.target.value)}
        />
        <Button variant="contained" color="primary" onClick={fetchReports} disabled={loading}>
          {loading ? "Loading..." : "Generate Analytics"}
        </Button>
      </Paper>

      {renderBody()}
    </Box>
  );
};
export default Reports;
