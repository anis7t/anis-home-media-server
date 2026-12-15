import { Suspense, lazy } from 'react';
import { Navigate, Route, Routes } from 'react-router';

import LibraryPage from '../features/library/LibraryPage';

const AccountPage = lazy(() => import('../features/account/AccountPage'));
const DevicesPage = lazy(() => import('../features/devices/DevicesPage'));
const DownloadPage = lazy(() => import('../features/download/DownloadPage'));
const ManagePage = lazy(() => import('../features/manage/ManagePage'));
const ManualPage = lazy(() => import('../features/manual/ManualPage'));
const MovieDetailsPage = lazy(() => import('../features/media-details/MovieDetailsPage'));
const PlayerPage = lazy(() => import('../features/playback/PlayerPage'));
const RemoteLoginPage = lazy(() => import('../features/remote-login/RemoteLoginPage'));
const TranscodeDashboardPage = lazy(() => import('../features/transcodes/TranscodeDashboardPage'));

export function AppRoutes() {
  return (
    <Suspense fallback={null}>
      <Routes>
        <Route path="/" element={<LibraryPage />} />
        {/*
          Splat routes, not `:filename`. Media filenames are relative paths
          ("2001 A Space Odyssey (1968) [BluRay]/2001...mp4") and contain
          slashes, so a single-segment param would only ever capture the first
          segment. The server solves the same problem with `<path:filename>`.
        */}
        <Route path="/movie/*" element={<MovieDetailsPage />} />
        <Route path="/watch/*" element={<PlayerPage />} />
        <Route path="/account" element={<AccountPage />} />
        <Route path="/remotelogin" element={<RemoteLoginPage />} />
        <Route path="/manage" element={<ManagePage />} />
        <Route path="/library-manage" element={<ManagePage />} />
        <Route path="/transcodes" element={<TranscodeDashboardPage />} />
        <Route path="/admin/transcodes" element={<TranscodeDashboardPage />} />
        <Route path="/devices" element={<DevicesPage />} />
        <Route path="/clients" element={<DevicesPage />} />
        <Route path="/download" element={<DownloadPage />} />
        <Route path="/app" element={<DownloadPage />} />
        <Route path="/android" element={<DownloadPage />} />
        <Route path="/manual" element={<ManualPage />} />
        <Route path="/help" element={<ManualPage />} />
        <Route path="/how-to-use" element={<ManualPage />} />
        <Route path="*" element={<Navigate to="/" replace />} />
      </Routes>
    </Suspense>
  );
}
