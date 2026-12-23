"""Mesures réelles à faible coût : compteurs différentiels, processus et HTTP."""
from collections import deque
from pathlib import Path
import threading
import time

import psutil

from app.core.console_hardware import HardwareTelemetry, optional_measurement, valid_number


def _counter_delta(current, previous, name):
    value = getattr(current, name, None)
    old = getattr(previous, name, None)
    if valid_number(value) and valid_number(old) and value >= old:
        return value - old
    return None


def _disk_sample(name, current, previous, elapsed):
    row = {'name': name}
    for access, operations in (('read', 'reads'), ('write', 'writes')):
        bytes_done = _counter_delta(current, previous, f'{access}_bytes')
        count = _counter_delta(current, previous, f'{access}_count')
        milliseconds = _counter_delta(current, previous, f'{access}_time')
        row[f'{access}_bps'] = (bytes_done or 0) / elapsed
        row[operations] = (count or 0) / elapsed
        if count and milliseconds is not None:
            row[f'{access}_latency_ms'] = round(milliseconds / count, 2)
    busy_ms = _counter_delta(current, previous, 'busy_time')
    if busy_ms is not None and busy_ms <= elapsed * 1050:
        row['busy_percent'] = round(min(100, busy_ms / elapsed / 10), 1)
    return row


class Telemetry:
    def __init__(self):
        self.parent=psutil.Process()
        self.processes={self.parent.pid:self.parent}
        self.previous={}
        self.lock=threading.Lock()
        self.total=self.errors=0
        self.latencies=deque(maxlen=600)
        self.events=deque(maxlen=100)
        self.hardware = HardwareTelemetry()
        self._disks_at = None
        self._previous_disks = {}
        self._links = {}
        self._next_links = 0

    def attach(self, app):
        from flask import g, request
        @app.before_request
        def _console_request_begin():
            g.cv_monitor_started=time.monotonic()
        @app.after_request
        def _console_request_end(response):
            elapsed=(time.monotonic()-g.get('cv_monitor_started',time.monotonic()))*1000
            self.record(request.path,response.status_code,elapsed)
            return response

    def record(self,path,status,elapsed):
        with self.lock:
            self.total+=1
            self.errors+=int(status>=400)
            self.latencies.append(elapsed)
            self.events.append({'path':str(path).split('?',1)[0][:240],'status':status,'ms':round(elapsed,1),'ts':time.time()})

    def rate(self,key,value,now):
        old=self.previous.get(key)
        self.previous[key]=(now,value)
        return max(0,(value-old[1])/max(.05,now-old[0])) if old else 0

    def sample(self, memory=None):
        now=time.monotonic()
        io = optional_measurement(psutil.disk_io_counters)
        disks = optional_measurement(psutil.disk_io_counters, perdisk=True, nowrap=False) or {}
        elapsed = max(.05, now - self._disks_at) if self._disks_at is not None else 1
        physical = [
            _disk_sample(name, disk, self._previous_disks.get(name), elapsed)
            for name, disk in disks.items()
        ]
        self._disks_at, self._previous_disks = now, disks
        if now >= self._next_links:
            self._links = optional_measurement(psutil.net_if_stats) or {}
            self._next_links = now + 10
        networks=[]
        for name,net in (psutil.net_io_counters(pernic=True) or {}).items():
            network = {'name':name,'upload_bps':self.rate('tx:'+name,net.bytes_sent,now),
                       'download_bps':self.rate('rx:'+name,net.bytes_recv,now),
                       'errors':net.errin+net.errout,'drops':net.dropin+net.dropout}
            link = self._links.get(name)
            if link is not None:
                network['up'] = link.isup
                if link.speed > 0:
                    network['link_speed_mbps'] = link.speed
                if link.mtu > 0:
                    network['mtu'] = link.mtu
            networks.append(network)
        children=self.parent.children(recursive=True)
        live={p.pid for p in children}|{self.parent.pid}
        for key in list(self.previous):
            if key.startswith(('p-read:','p-write:')) and int(key.rsplit(':',1)[1]) not in live:
                self.previous.pop(key,None)
        for pid in list(self.processes):
            if pid not in live: self.processes.pop(pid,None)
        rows=[]
        for candidate in [self.parent,*children]:
            process=self.processes.setdefault(candidate.pid,candidate)
            try:
                with process.oneshot():
                    command=process.cmdline()
                    script=next((Path(a).name for a in command if a.endswith('.py')),process.name())
                    data=process.io_counters()
                    rows.append({'pid':process.pid,'name':process.name(),'role':script,
                                 'cpu':round(process.cpu_percent()/max(1,psutil.cpu_count() or 1),1),
                                 'ram':process.memory_info().rss,'threads':process.num_threads(),
                                 'read_bps':self.rate(f'p-read:{process.pid}',data.read_bytes,now),
                                 'write_bps':self.rate(f'p-write:{process.pid}',data.write_bytes,now),
                                 'age':max(0,time.time()-process.create_time()),'state':process.status()})
            except (psutil.Error,OSError): pass
        rows.sort(key=lambda r:(-r['cpu'],-r['ram']))
        with self.lock:
            latencies=sorted(self.latencies)
            http={'total':self.total,'errors':self.errors,'rps':self.rate('http-total',self.total,now),
                  'errors_per_second':self.rate('http-errors',self.errors,now),
                  'p50_ms':round(latencies[len(latencies)//2],1) if latencies else 0,
                  'p95_ms':round(latencies[min(len(latencies)-1,int(len(latencies)*.95))],1) if latencies else 0,
                  'recent':list(self.events)[-50:]}
        if memory is None:
            memory = optional_measurement(psutil.virtual_memory)
        return {'hardware':self.hardware.sample(now, memory),
                'processes':rows[:100],'network_interfaces':networks,'physical_disks':physical,'http':http,
                'disk_read_bps':self.rate('disk-read',io.read_bytes if io else 0,now),
                'disk_write_bps':self.rate('disk-write',io.write_bytes if io else 0,now),
                'threads_detail':[{'name':t.name,'id':t.native_id,'daemon':t.daemon} for t in threading.enumerate()]}
