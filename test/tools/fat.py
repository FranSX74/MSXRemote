# fat.py IMAGE ls | get NAME OUT | put SRC NAME  -- root dir of the FAT16 partition at LBA 1
import sys,struct
img=sys.argv[1]; f=open(img,'r+b')
base=512
f.seek(base); bs=f.read(512)
bps,spc,res,nf,nroot,tot16,media,spf=struct.unpack('<HBHBHHBH',bs[11:24])
fat_off=base+res*bps; root_off=fat_off+nf*spf*bps; data_off=root_off+nroot*32
cl=spc*bps
def fat_get(n):
    f.seek(fat_off+2*n); return struct.unpack('<H',f.read(2))[0]
def fat_set(n,v):
    for i in range(nf):
        f.seek(fat_off+i*spf*bps+2*n); f.write(struct.pack('<H',v))
def entries():
    f.seek(root_off); raw=f.read(nroot*32)
    for i in range(nroot):
        e=raw[32*i:32*i+32]
        if e[0]==0: break
        if e[0]==0xE5 or e[11]&0x08: continue
        yield i,e
def fname(e): 
    n=e[0:8].decode('latin1').rstrip(); x=e[8:11].decode('latin1').rstrip()
    return n+('.'+x if x else '')
cmd=sys.argv[2]
if cmd=='ls':
    for i,e in entries(): print(fname(e), struct.unpack('<I',e[28:32])[0], 'DIR' if e[11]&0x10 else '')
elif cmd=='get':
    for i,e in entries():
        if fname(e)==sys.argv[3]:
            size=struct.unpack('<I',e[28:32])[0]; c=struct.unpack('<H',e[26:28])[0]; out=b''
            while c<0xFFF8 and len(out)<size:
                f.seek(data_off+(c-2)*cl); out+=f.read(cl); c=fat_get(c)
            open(sys.argv[4],'wb').write(out[:size])
elif cmd=='put':
    data=open(sys.argv[3],'rb').read(); name=sys.argv[4].upper()
    n,_,x=name.partition('.'); ent_name=(n.ljust(8)+x.ljust(3)).encode()
    for i,e in entries(): assert fname(e)!=name, 'exists'
    need=max(1,(len(data)+cl-1)//cl); total=(tot16 or struct.unpack('<I',bs[32:36])[0])
    nclus=(total-(data_off-base)//bps)//spc
    free=[c for c in range(2,nclus+2) if fat_get(c)==0][:need]
    for k,c in enumerate(free):
        fat_set(c, free[k+1] if k+1<len(free) else 0xFFFF)
        f.seek(data_off+(c-2)*cl); f.write(data[k*cl:(k+1)*cl].ljust(cl,b'\0'))
    f.seek(root_off); raw=f.read(nroot*32)
    slot=next(i for i in range(nroot) if raw[32*i] in (0,0xE5))
    e=ent_name+bytes([0x20])+bytes(10)+struct.pack('<HHHI',0,0x5B7C,free[0],len(data))
    f.seek(root_off+32*slot); f.write(e)
elif cmd=='del':
    for i,e in entries():
        if fname(e)==sys.argv[3].upper():
            c=struct.unpack('<H',e[26:28])[0]
            while 2<=c<0xFFF8:
                n=fat_get(c); fat_set(c,0); c=n
            f.seek(root_off+32*i); f.write(b'\xE5')
elif cmd in ('lsdir','getdir'):
    # lsdir DIR | getdir DIR NAME OUT : one level below the root
    def chain(c):
        out=b''
        while 2<=c<0xFFF8:
            f.seek(data_off+(c-2)*cl); out+=f.read(cl); c=fat_get(c)
        return out
    for i,e in entries():
        if fname(e)==sys.argv[3].upper() and e[11]&0x10:
            raw=chain(struct.unpack('<H',e[26:28])[0])
            for k in range(0,len(raw),32):
                d=raw[k:k+32]
                if d[0]==0: break
                if d[0] in (0xE5,0x2E) or d[11]&0x08: continue
                size=struct.unpack('<I',d[28:32])[0]
                if cmd=='lsdir': print(fname(d), size)
                elif fname(d)==sys.argv[4].upper():
                    open(sys.argv[5],'wb').write(chain(struct.unpack('<H',d[26:28])[0])[:size])
