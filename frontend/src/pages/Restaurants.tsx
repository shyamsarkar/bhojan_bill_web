import React, { useEffect, useState } from 'react';
import {
  BarChart,
  AttachMoney,
  CalendarToday,
  ShoppingBag,
  Receipt,
  LocalOffer,
  RoomService,
} from '@mui/icons-material';
import { getReports, ReportData } from '@/services/api.service';
import { formatINR } from '@/lib/billing';
import { CATEGORY_SALES_BASIS_LABEL, normalizeReportView } from '@/lib/reports';

const Restaurants: React.FC = () => {
  const [report, setReport] = useState<ReportData | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const data = await getReports();
        setReport(data);
        setError(null);
      } catch (err) {
        console.error(err);
        setError('Unable to load dashboard metrics.');
      }
    };
    fetchData();
  }, []);

  const view = normalizeReportView(report);

  const stats = [
    { title: 'Total Revenue', value: view ? view.totalRevenue : 'Loading...', icon: AttachMoney, color: 'text-green-600' },
    { title: 'Orders Completed', value: view ? view.totalOrders : 'Loading...', icon: ShoppingBag, color: 'text-blue-600' },
    { title: 'Taxes Collected', value: view ? view.totalTax : 'Loading...', icon: Receipt, color: 'text-purple-600' },
    { title: 'Discounts Offered', value: view ? view.totalDiscount : 'Loading...', icon: LocalOffer, color: 'text-orange-600' },
    { title: 'Service Charges', value: view ? view.totalServiceCharge : 'Loading...', icon: RoomService, color: 'text-teal-600' },
  ];

  return (
    <div className="space-y-8">
      <div>
        <h1 className="text-3xl font-bold text-gray-900 mb-2">Live Dashboard</h1>
        <p className="text-gray-600">Welcome to BhojanBill POS. Realtime operational overview.</p>
        {view && view.hasDateRange && (
          <p className="text-xs text-slate-500 mt-1">
            Reporting basis: {view.dateRangeLabel} — completed orders only.
          </p>
        )}
        {view && view.missingSections.length > 0 && (
          <p className="text-xs text-amber-700 mt-1">
            Incomplete metrics payload (missing: {view.missingSections.join(', ')}). Unavailable values are shown as &mdash;.
          </p>
        )}
        {error && <p className="text-sm text-red-600 mt-2">{error}</p>}
      </div>

      {/* Stats Grid */}
      <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-5 gap-4">
        {stats.map((stat, index) => (
          <div key={index} className="bg-white p-5 rounded-xl shadow-sm border border-gray-200 hover:shadow-md transition-shadow duration-200">
            <div className="flex items-center justify-between">
              <div>
                <p className="text-xs font-medium text-gray-600 mb-1">{stat.title}</p>
                <p className="text-xl font-bold text-gray-900">{stat.value}</p>
              </div>
              <div className={`p-2.5 rounded-lg bg-gray-50 ${stat.color}`}>
                <stat.icon className="w-5 h-5" />
              </div>
            </div>
          </div>
        ))}
      </div>

      {/* Details Lists */}
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
        <div className="bg-white p-6 rounded-xl shadow-sm border border-gray-200">
          <div className="flex items-center justify-between mb-4">
            <h3 className="text-lg font-semibold text-gray-900">Revenue by Payment Methods</h3>
            <BarChart className="w-5 h-5 text-gray-400" />
          </div>
          <div className="space-y-3">
            {!view ? (
              <p className="text-slate-500 italic text-sm">Loading payment breakdown...</p>
            ) : !view.paymentModesAvailable ? (
              <p className="text-slate-500 italic text-sm">Payment breakdown unavailable.</p>
            ) : view.paymentModes.length === 0 ? (
              <p className="text-slate-500 italic text-sm">No transaction details yet.</p>
            ) : (
              view.paymentModes.map((mode) => (
                <div key={mode.mode} className="flex justify-between items-center p-2.5 bg-slate-50 rounded">
                  <span className="font-semibold text-sm text-slate-700">{mode.mode}</span>
                  <span className="font-bold text-slate-800">{formatINR(mode.revenue)}</span>
                </div>
              ))
            )}
          </div>
        </div>

        <div className="bg-white p-6 rounded-xl shadow-sm border border-gray-200">
          <div className="flex items-center justify-between mb-4">
            <div>
              <h3 className="text-lg font-semibold text-gray-900">Gross Item Sales by Category</h3>
              <p className="text-xs text-slate-500">{view?.categoryBasisLabel ?? CATEGORY_SALES_BASIS_LABEL}</p>
            </div>
            <CalendarToday className="w-5 h-5 text-gray-400" />
          </div>
          <div className="space-y-3">
            {!view ? (
              <p className="text-slate-500 italic text-sm">Loading category sales...</p>
            ) : !view.categoriesAvailable ? (
              <p className="text-slate-500 italic text-sm">Category breakdown unavailable.</p>
            ) : view.categories.length === 0 ? (
              <p className="text-slate-500 italic text-sm">No category sales recorded.</p>
            ) : (
              view.categories.map((cat) => (
                <div key={cat.category} className="flex justify-between items-center p-2.5 bg-slate-50 rounded">
                  <span className="font-semibold text-sm text-slate-700">{cat.category}</span>
                  <span className="font-bold text-slate-800">{formatINR(cat.gross_sales)}</span>
                </div>
              ))
            )}
          </div>
        </div>
      </div>
    </div>
  );
};

export default Restaurants;
